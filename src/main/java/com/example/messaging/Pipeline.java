package com.example.messaging;

import com.example.messaging.gateway.*;
import com.example.messaging.queue.*;
import com.example.messaging.sender.SenderRegistry;
import com.example.messaging.store.*;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.MeterRegistry;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import java.time.Duration;
import java.time.Instant;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.Executors;
import java.util.concurrent.Semaphore;

/** Orchestrates durable state changes; queue ACK follows the committed state. */
public final class Pipeline {
    private static final Logger log=LoggerFactory.getLogger(Pipeline.class);
    private final MessageStore store;
    private final MessageQueue queue;
    private final ProviderGateway gateway;
    private final ObjectMapper mapper;
    private final MeterRegistry metrics;
    private final int rate, maxAttempts, batch;
    private final String rateScope;
    private final Duration lease;
    private final boolean simulateDelivery;
    private final SenderRegistry senders;
    public Pipeline(MessageStore store, MessageQueue queue, ProviderGateway gateway, ObjectMapper mapper,
                    MeterRegistry metrics, int rate, int maxAttempts, int batch, String rateScope,
                    Duration lease, boolean simulateDelivery) {
        this(store,queue,gateway,mapper,metrics,rate,maxAttempts,batch,rateScope,lease,simulateDelivery,null);
    }
    /** With a registry, messages that name a sender also respect its rate and its BM's daily limit. */
    public Pipeline(MessageStore store, MessageQueue queue, ProviderGateway gateway, ObjectMapper mapper,
                    MeterRegistry metrics, int rate, int maxAttempts, int batch, String rateScope,
                    Duration lease, boolean simulateDelivery, SenderRegistry senders) {
        if(rate<1 || rate>100_000 || maxAttempts<1 || batch<1 || batch>500 || lease.toSeconds()<10)
            throw new IllegalArgumentException("Invalid pipeline capacity/lease configuration");
        this.store=store;this.queue=queue;this.gateway=gateway;this.mapper=mapper;this.metrics=metrics;
        this.rate=rate;this.maxAttempts=maxAttempts;this.batch=batch;this.rateScope=rateScope;
        this.lease=lease;this.simulateDelivery=simulateDelivery;this.senders=senders;
    }
    public int dispatchOnce() {
        var entries=store.claimOutbox(batch,Duration.ofSeconds(90));
        Semaphore permits=new Semaphore(16);
        try(var publications=Executors.newVirtualThreadPerTaskExecutor()) {
            for(var entry:entries) publications.submit(()->{
                boolean acquired=false;
                try {
                    permits.acquire();acquired=true;
                    queue.publish(entry.messageId());
                    store.markPublished(entry);
                    metrics.counter("messaging.outbox.published").increment();
                } catch(Exception ex) {
                    // A timed-out SQS publish may have succeeded. Repeated UUIDs are fenced by the DB claim.
                    store.releaseOutbox(entry,Duration.ofSeconds(5));
                    log.warn("Outbox publication postponed for {} ({})",entry.messageId(),ex.getClass().getSimpleName());
                    if(ex instanceof InterruptedException)Thread.currentThread().interrupt();
                } finally {if(acquired)permits.release();}
            });
        }
        return entries.size();
    }
    public void process(Delivery delivery) throws InterruptedException {
        try {
            SenderRegistry.Sender sender=null;
            if(senders!=null){
                String senderId=store.get(delivery.messageId()).map(StoredMessage::senderId).orElse(null);
                if(senderId!=null){
                    sender=senders.findSender(senderId).orElse(null);
                    if(sender!=null && !sender.usable()){
                        // Paused number or BM: keep the message pending, no attempt is spent.
                        metrics.counter("messaging.sender.paused").increment();
                        queue.postpone(delivery,Duration.ofMinutes(10));
                        return;
                    }
                }
            }
            Duration delay=store.reserveRate(rateScope,rate);
            if(sender!=null){
                Duration senderDelay=store.reserveRate(rateScope+":sender:"+sender.phoneNumberId(),sender.messagesPerSecond());
                if(senderDelay.compareTo(delay)>0) delay=senderDelay;
            }
            if(delay.compareTo(Duration.ofSeconds(30))>0){
                Duration visibility=delay.plus(lease).plusSeconds(10);
                if(visibility.compareTo(Duration.ofHours(12))>0){queue.postpone(delivery,Duration.ofMinutes(10));return;}
                queue.postpone(delivery,visibility);
            }
            if(!delay.isNegative() && !delay.isZero()) Thread.sleep(delay);
            var claimed=store.claimMessage(delivery.messageId(),lease);
            if(claimed.isEmpty()) { queue.acknowledge(delivery);return; }
            StoredMessage message=claimed.get();
            if(sender!=null){
                // Meta limits business-initiated messages per BM (unique recipients, rolling 24h).
                var daily=senders.reserveDaily(sender.bmKey(),message.recipient());
                if(!daily.allowed()){
                    Duration wait=daily.retryAfter()==null?Duration.ofMinutes(10):daily.retryAfter();
                    store.defer(message,"BM_"+daily.outcome().name(),wait);
                    metrics.counter("messaging.sender.deferred","reason",daily.outcome().name()).increment();
                    queue.acknowledge(delivery);
                    return;
                }
            }
            SendResult result;
            try { result=gateway.send(message.id(),message.recipient(),mapper.readTree(message.templateJson()),message.senderId()); }
            catch(Exception ex) {
                // Once a gateway call starts, an unclassified failure is potentially an external side effect.
                result=new SendResult(Outcome.UNKNOWN,null,"GATEWAY_UNCERTAIN",Duration.ZERO);
                if(ex instanceof InterruptedException) Thread.currentThread().interrupt();
            }
            switch(result.outcome()) {
                case ACCEPTED -> {
                    store.accept(message,result.providerId());
                    if(simulateDelivery) store.webhook(new WebhookEvent(message.id(),result.providerId(),"DELIVERED",null,Instant.now()));
                }
                case RETRYABLE -> {
                    if(message.attemptCount()>=maxAttempts) store.finish(message,"FAILED","RETRIES_EXHAUSTED:"+result.errorCode());
                    else {
                        long backoff=ThreadLocalRandom.current().nextLong(1,Math.min(300,1L<<Math.min(8,message.attemptCount()))+1);
                        Duration wait=Duration.ofSeconds(backoff);
                        if(result.retryAfter()!=null && result.retryAfter().compareTo(wait)>0) wait=result.retryAfter();
                        store.retry(message,result.errorCode(),wait);
                    }
                }
                case PERMANENT -> store.finish(message,"FAILED",result.errorCode());
                case UNKNOWN -> store.finish(message,"UNKNOWN",result.errorCode());
            }
            metrics.counter("messaging.submissions", "outcome",result.outcome().name()).increment();
            queue.acknowledge(delivery);
        } catch(InterruptedException ex) { throw ex; }
        catch(Exception ex) {
            // Never resend here. Redelivery is decided by the persisted state and fenced lease.
            log.warn("Processing postponed for {} ({})",delivery.messageId(),ex.getClass().getSimpleName());
            metrics.counter("messaging.processing.errors").increment();
            try { queue.postpone(delivery,Duration.ofSeconds(5)); } catch(Exception ignored) { }
        }
    }
}
