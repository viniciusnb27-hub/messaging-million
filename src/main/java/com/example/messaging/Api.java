package com.example.messaging;

import com.example.messaging.gateway.WebhookSupport;
import com.example.messaging.store.*;
import com.example.messaging.pilot.*;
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
    public Api(MessageStore store,Environment environment,PilotPolicy pilotPolicy,PilotBudget pilotBudget){
        this.store=store;this.environment=environment;this.pilotPolicy=pilotPolicy;this.pilotBudget=pilotBudget;
    }
    public record Recipient(@NotBlank @Pattern(regexp="^\\+[1-9]\\d{6,14}$") String phone,
                            @NotBlank @Size(max=500) String consentReference) {}
    public record Batch(@NotBlank @Size(max=120) String campaignId,
                        @NotNull JsonNode template,
                        @NotNull @Future Instant expiresAt,
                        @NotEmpty @Size(max=500) List<@NotNull @Valid Recipient> recipients) {}
    @PostMapping("/v1/messages")
    @ResponseStatus(HttpStatus.ACCEPTED)
    public Map<String,Object> enqueue(@Valid @RequestBody Batch body){
        if ("twilio-rcs".equals(environment.getProperty("messaging.mode")))
            throw new ResponseStatusException(HttpStatus.CONFLICT, "Use /v1/rcs/messages for RCS");
        JsonNode template=body.template();
        if(!template.isObject() || !template.path("name").asText().matches("[a-z0-9_]{1,512}") ||
           !template.path("language").path("code").asText().matches("[a-zA-Z_]{2,16}"))
            throw new IllegalArgumentException("An approved template name and language.code are required");
        for(var recipient:body.recipients()) {
            String rejection=pilotPolicy.rejectionCode(body.campaignId(),recipient.phone(),template);
            if(rejection!=null)throw new PilotRejectedException(rejection);
        }
        var items=body.recipients().stream().map(r->new NewMessage(body.campaignId(),r.phone(),template.toString(),r.consentReference(),body.expiresAt())).toList();
        var ids=store.enqueue(items);
        return Map.of("messageIds",ids,"requested",items.size(),"mode",environment.getRequiredProperty("messaging.mode"));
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
        String secret=environment.getProperty("messaging.meta.app-secret","");
        if(secret.isBlank() || !WebhookSupport.verify(body,signature,secret))throw new ResponseStatusException(HttpStatus.UNAUTHORIZED);
        for(var event:WebhookSupport.parse(body))store.webhook(event);
        return Map.of("status","ok");
    }
    @ExceptionHandler(IllegalArgumentException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String,String> badRequest(IllegalArgumentException ex){return Map.of("error","Invalid input or conflicting campaign recipient. Check the request and idempotency key.");}
    @ExceptionHandler(PilotRejectedException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String,String> pilotRejected(PilotRejectedException ex){return Map.of("error",ex.code());}
}
