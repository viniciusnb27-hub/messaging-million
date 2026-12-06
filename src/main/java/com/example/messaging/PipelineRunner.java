package com.example.messaging;

import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.queue.MessageQueue;
import com.example.messaging.sender.SenderRegistry;
import com.example.messaging.store.MessageStore;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.MeterRegistry;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.SmartLifecycle;
import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;
import java.time.Duration;
import java.util.concurrent.*;

@Component
public final class PipelineRunner implements SmartLifecycle {
    private static final Logger log=LoggerFactory.getLogger(PipelineRunner.class);
    private final MessageStore store;
    private final MessageQueue queue;
    private final Pipeline pipeline;
    private final int workers;
    private final boolean enabled;
    private volatile boolean running;
    private ExecutorService consumers;
    private ScheduledExecutorService scheduler;
    public PipelineRunner(MessageStore store, MessageQueue queue, ProviderGateway gateway, ObjectMapper mapper,
                          MeterRegistry metrics, Environment e, SenderRegistry senders) {
        this.store=store;this.queue=queue;
        this.workers=e.getRequiredProperty("messaging.workers",Integer.class);
        this.enabled=e.getRequiredProperty("messaging.workers-enabled",Boolean.class);
        int lease=e.getRequiredProperty("messaging.lease-seconds",Integer.class);
        String timeoutProperty = "twilio-rcs".equals(e.getProperty("messaging.mode"))
                ? "messaging.rcs.request-timeout-seconds" : "messaging.meta.request-timeout-seconds";
        int timeout=e.getRequiredProperty(timeoutProperty,Integer.class);
        int visibility=e.getRequiredProperty("messaging.visibility-seconds",Integer.class);
        int rate=e.getRequiredProperty("messaging.rate",Integer.class);
        if(workers<1 || workers>256 || timeout<1 || timeout+10>=lease || visibility<=lease || workers/(double)rate+timeout+10>=visibility)
            throw new IllegalArgumentException("Workers, HTTP timeout, lease and queue visibility are inconsistent");
        pipeline=new Pipeline(store,queue,gateway,mapper,metrics,rate,
            e.getRequiredProperty("messaging.max-attempts",Integer.class), e.getRequiredProperty("messaging.dispatch-batch",Integer.class),
            e.getRequiredProperty("messaging.rate-scope"),Duration.ofSeconds(lease),e.getRequiredProperty("messaging.mode").equals("mock"),
            "twilio-rcs".equals(e.getProperty("messaging.mode")) ? null : senders);
    }
    @Override public synchronized void start() {
        if(running || !enabled)return;
        running=true;
        consumers=Executors.newVirtualThreadPerTaskExecutor();
        scheduler=Executors.newScheduledThreadPool(2);
        scheduler.scheduleWithFixedDelay(()->guard(()->pipeline.dispatchOnce()),0,100,TimeUnit.MILLISECONDS);
        scheduler.scheduleWithFixedDelay(()->guard(()->store.recover()),1,5,TimeUnit.SECONDS);
        for(int i=0;i<workers;i++)consumers.submit(this::consume);
    }
    private void guard(Runnable operation) {
        try { operation.run(); }catch(Exception e){log.warn("Scheduled operation failed ({})",e.getClass().getSimpleName());}
    }
    private void consume() {
        while(running && !Thread.currentThread().isInterrupted()) {
            try {
                // One receipt per worker avoids reserving a batch that waits beyond visibility.
                for(var delivery:queue.receive(1,Duration.ofSeconds(1)))pipeline.process(delivery);
            }catch(InterruptedException e){Thread.currentThread().interrupt();return;}
            catch(Exception e){log.warn("Queue poll failed ({})",e.getClass().getSimpleName());try{Thread.sleep(1000);}catch(InterruptedException interrupted){Thread.currentThread().interrupt();return;}}
        }
    }
    @Override public synchronized void stop(){running=false;if(scheduler!=null)scheduler.shutdownNow();if(consumers!=null)consumers.shutdownNow();}
    @Override public boolean isRunning(){return running;}
    @Override public boolean isAutoStartup(){return enabled;}
}
