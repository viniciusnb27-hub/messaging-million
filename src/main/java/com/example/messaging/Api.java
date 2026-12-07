package com.example.messaging;

import com.example.messaging.gateway.WebhookSupport;
import com.example.messaging.store.*;
import com.example.messaging.pilot.*;
import com.example.messaging.sender.BmTokens;
import com.example.messaging.sender.SenderRegistry;
import com.fasterxml.jackson.databind.JsonNode;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.core.env.Environment;
import org.springframework.http.*;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import java.time.Instant;
import java.util.*;

@RestController
public class Api {
    private final MessageStore store;
    private final Environment environment;
    private final PilotPolicy pilotPolicy;
    private final PilotBudget pilotBudget;
    private final SenderRegistry senders;
    private final BmTokens tokens;
    public Api(MessageStore store,Environment environment,PilotPolicy pilotPolicy,PilotBudget pilotBudget,
               SenderRegistry senders,BmTokens tokens){
        this.store=store;this.environment=environment;this.pilotPolicy=pilotPolicy;this.pilotBudget=pilotBudget;
        this.senders=senders;this.tokens=tokens;
    }
    /** template is optional: when present it replaces the batch template for this recipient (personalized variables). */
    public record Recipient(@NotBlank @Pattern(regexp="^\\+[1-9]\\d{6,14}$") String phone,
                            @NotBlank @Size(max=500) String consentReference,
                            JsonNode template) {}
    /** senderId (Meta phone_number_id) is optional: without it the default sender is used. */
    public record Batch(@NotBlank @Size(max=120) String campaignId,
                        @NotNull JsonNode template,
                        @NotNull @Future Instant expiresAt,
                        @NotEmpty @Size(max=500) List<@NotNull @Valid Recipient> recipients,
                        @Pattern(regexp="^[0-9]{5,32}$") String senderId) {}
    public record AccountRequest(@Size(max=120) String displayName,
                                 @NotNull @Min(1) @Max(10_000_000) Integer dailyLimit,
                                 Boolean enabled) {}
    public record SenderRequest(@NotBlank @Pattern(regexp="^[a-z0-9][a-z0-9_-]{0,63}$") String bmKey,
                                @NotBlank @Pattern(regexp="^[0-9]{5,32}$") String wabaId,
                                @Size(max=32) String displayPhoneNumber,
                                @Min(1) @Max(1000) Integer messagesPerSecond,
                                @Pattern(regexp="^/(messages|marketing_messages)$") String messagePath,
                                Boolean enabled) {}
    public record Lookup(@NotEmpty @Size(max=500) List<@NotNull UUID> ids) {}
    @PostMapping("/v1/messages")
    @ResponseStatus(HttpStatus.ACCEPTED)
    public Map<String,Object> enqueue(@Valid @RequestBody Batch body){
        if ("twilio-rcs".equals(environment.getProperty("messaging.mode")))
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Use /v1/rcs/messages for RCS");
        JsonNode template=body.template();
        requireTemplate(template);
        if(body.senderId()!=null){
            var sender=senders.findSender(body.senderId())
                .orElseThrow(()->new ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY,"Unknown senderId: register it in /v1/meta/senders"));
            if("meta".equals(environment.getProperty("messaging.mode")) && tokens.token(sender.bmKey()).isEmpty())
                throw new ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY,"No token configured for the sender's BM");
        }
        var items=new ArrayList<NewMessage>(body.recipients().size());
        for(var recipient:body.recipients()) {
            JsonNode effective=recipient.template()==null?template:recipient.template();
            if(recipient.template()!=null){
                requireTemplate(effective);
                // Personalization changes variables only, never which approved template is sent.
                if(!effective.path("name").equals(template.path("name"))
                        || !effective.path("language").path("code").equals(template.path("language").path("code")))
                    throw new IllegalArgumentException("Recipient template must keep the batch template name and language");
            }
            String rejection=pilotPolicy.rejectionCode(body.campaignId(),recipient.phone(),effective);
            if(rejection!=null)throw new PilotRejectedException(rejection);
            items.add(new NewMessage(body.campaignId(),recipient.phone(),effective.toString(),recipient.consentReference(),body.expiresAt(),body.senderId()));
        }
        var ids=store.enqueue(items);
        return Map.of("messageIds",ids,"requested",items.size(),"mode",environment.getRequiredProperty("messaging.mode"));
    }
    private static void requireTemplate(JsonNode template){
        if(template==null || !template.isObject() || !template.path("name").asText().matches("[a-z0-9_]{1,512}") ||
           !template.path("language").path("code").asText().matches("[a-zA-Z_]{2,16}"))
            throw new IllegalArgumentException("An approved template name and language.code are required");
    }
    @PostMapping("/v1/messages/lookup")
    public Map<String,Object> lookup(@Valid @RequestBody Lookup body){
        return Map.of("messages",store.lookup(body.ids()));
    }
    @GetMapping("/v1/meta/accounts")
    public List<Map<String,Object>> accounts(){
        var out=new ArrayList<Map<String,Object>>();
        for(var account:senders.accounts()){
            var item=new LinkedHashMap<String,Object>();
            item.put("bmKey",account.bmKey());item.put("displayName",account.displayName());
            item.put("dailyLimit",account.dailyLimit());item.put("usedLast24h",senders.usedToday(account.bmKey()));
            item.put("enabled",account.enabled());item.put("tokenConfigured",tokens.token(account.bmKey()).isPresent());
            out.add(item);
        }
        return out;
    }
    @PutMapping("/v1/meta/accounts/{bmKey}")
    public SenderRegistry.BusinessAccount putAccount(@PathVariable String bmKey,@Valid @RequestBody AccountRequest body){
        return senders.upsertAccount(bmKey,body.displayName(),body.dailyLimit(),body.enabled()==null||body.enabled());
    }
    @GetMapping("/v1/meta/senders")
    public List<SenderRegistry.Sender> senderList(){return senders.senders();}
    @PutMapping("/v1/meta/senders/{phoneNumberId}")
    public SenderRegistry.Sender putSender(@PathVariable String phoneNumberId,@Valid @RequestBody SenderRequest body){
        return senders.upsertSender(phoneNumberId,body.bmKey(),body.wabaId(),body.displayPhoneNumber(),
            body.messagesPerSecond()==null?10:body.messagesPerSecond(),
            body.messagePath()==null?"/messages":body.messagePath(),
            body.enabled()==null||body.enabled());
    }
    /** Read-only proxy: templates of the sender's WABA, fetched with its BM token. */
    @GetMapping("/v1/meta/senders/{phoneNumberId}/templates")
    public Map<String,Object> templates(@PathVariable String phoneNumberId) throws Exception {
        var sender=senders.findSender(phoneNumberId).orElseThrow(()->new ResponseStatusException(HttpStatus.NOT_FOUND));
        if(!"meta".equals(environment.getProperty("messaging.mode")))
            throw new ResponseStatusException(HttpStatus.CONFLICT,"Template listing needs MESSAGING_MODE=meta");
        String token=tokens.token(sender.bmKey())
            .orElseThrow(()->new ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY,"No token configured for the sender's BM"));
        var client=new com.example.messaging.gateway.MetaTemplateClient(new com.fasterxml.jackson.databind.ObjectMapper(),
            java.net.URI.create("https://graph.facebook.com"),environment.getRequiredProperty("messaging.meta.api-version"),
            java.time.Duration.ofSeconds(environment.getProperty("messaging.meta.request-timeout-seconds",Integer.class,15)));
        try {
            return Map.of("wabaId",sender.wabaId(),"bmKey",sender.bmKey(),"data",client.list(sender.wabaId(),token));
        } catch(java.io.IOException unavailable){
            throw new ResponseStatusException(HttpStatus.BAD_GATEWAY,"Meta did not return the templates");
        }
    }
    @GetMapping("/v1/campaigns/{campaignId}/stats")
    public Map<String,Long> stats(@PathVariable String campaignId){return store.stats(campaignId);}
    @GetMapping("/v1/messages/{id}")
    public Map<String,Object> message(@PathVariable UUID id){
        var message=store.get(id).orElseThrow(()->new ResponseStatusException(HttpStatus.NOT_FOUND));
        var out=new LinkedHashMap<String,Object>();
        out.put("id",message.id());out.put("campaignId",message.campaignId());out.put("status",message.status());
        out.put("providerId",message.providerId());out.put("attemptCount",message.attemptCount());out.put("expiresAt",message.expiresAt());
        return out;
    }
    @GetMapping("/v1/runtime")
    public Map<String,Object> runtime(){
        var out=new LinkedHashMap<String,Object>();
        out.put("mode",environment.getRequiredProperty("messaging.mode"));
        out.put("queueMode",environment.getRequiredProperty("messaging.queue-mode"));
        out.put("messagesPerSecond",environment.getRequiredProperty("messaging.rate",Integer.class));
        out.put("workers",environment.getRequiredProperty("messaging.workers",Integer.class));
        out.put("pilotEnabled",pilotPolicy.enabled());
        out.put("pilotCampaignId",pilotPolicy.campaignId());
        out.put("pilotTemplateName",pilotPolicy.templateName());
        out.put("pilotTemplateLanguage",pilotPolicy.templateLanguage());
        out.put("pilotMaxRequests",pilotPolicy.maxRequests());
        out.put("pilotUsedRequests",pilotPolicy.enabled()?pilotBudget.used(pilotPolicy.campaignId()):0L);
        out.put("pilotAllowedRecipientsCount",pilotPolicy.allowedRecipientsCount());
        return out;
    }
    @GetMapping(value="/webhooks/whatsapp",produces=MediaType.TEXT_PLAIN_VALUE)
    public String verify(@RequestParam("hub.mode") String mode,@RequestParam("hub.verify_token") String token,@RequestParam("hub.challenge") String challenge){
        if ("twilio-rcs".equals(environment.getProperty("messaging.mode")))
            throw new ResponseStatusException(HttpStatus.NOT_FOUND);
        String expected=environment.getProperty("messaging.meta.verify-token","");
        if(!mode.equals("subscribe") || expected.isBlank() || !java.security.MessageDigest.isEqual(expected.getBytes(java.nio.charset.StandardCharsets.UTF_8),token.getBytes(java.nio.charset.StandardCharsets.UTF_8)))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN);
        return challenge;
    }
    @PostMapping("/webhooks/whatsapp")
    public Map<String,String> webhook(@RequestBody byte[] body,@RequestHeader(name="X-Hub-Signature-256",required=false) String signature){
        if ("twilio-rcs".equals(environment.getProperty("messaging.mode")))
            throw new ResponseStatusException(HttpStatus.NOT_FOUND);
        boolean signed=false;
        for(String secret:WebhookSecrets.from(environment)) if(WebhookSupport.verify(body,signature,secret)){signed=true;break;}
        if(!signed)throw new ResponseStatusException(HttpStatus.UNAUTHORIZED);
        for(var event:WebhookSupport.parse(body))store.webhook(event);
        return Map.of("status","ok");
    }
    @ExceptionHandler(IdempotencyConflictException.class)
    @ResponseStatus(HttpStatus.CONFLICT)
    public Map<String,String> idempotencyConflict(IdempotencyConflictException ex){
        return Map.of("error","IDEMPOTENCY_CONFLICT");
    }
    @ExceptionHandler(IllegalArgumentException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String,String> badRequest(IllegalArgumentException ex){return Map.of("error","Invalid input. Check the request fields.");}
    @ExceptionHandler(PilotRejectedException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String,String> pilotRejected(PilotRejectedException ex){return Map.of("error",ex.code());}
}
