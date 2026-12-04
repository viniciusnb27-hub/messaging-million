package com.example.messaging;

import jakarta.servlet.*;
import jakarta.servlet.http.*;
import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;
import org.springframework.web.filter.OncePerRequestFilter;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;

@Component
public class ApiAuthentication extends OncePerRequestFilter {
    private final byte[] key;
    public ApiAuthentication(Environment environment){key=environment.getRequiredProperty("messaging.api-key").getBytes(StandardCharsets.UTF_8);}
    @Override protected void doFilterInternal(HttpServletRequest request,HttpServletResponse response,FilterChain chain)throws ServletException,IOException {
        if(request.getContentLengthLong()>1_048_576){response.sendError(413);return;}
        String path=request.getRequestURI();
        if(!path.equals("/actuator/health") && !path.equals("/webhooks/whatsapp") && !path.equals("/webhooks/twilio/rcs")){
            String provided=request.getHeader("X-API-Key");
            if(provided==null || !MessageDigest.isEqual(key,provided.getBytes(StandardCharsets.UTF_8))){response.sendError(401);return;}
        }
        // Enforce the bound for chunked bodies too, before JSON allocation or signature parsing.
        byte[] body=request.getInputStream().readNBytes(1_048_577);
        if(body.length>1_048_576){response.sendError(413);return;}
        chain.doFilter(new HttpServletRequestWrapper(request){
            @Override public int getContentLength(){return body.length;}
            @Override public long getContentLengthLong(){return body.length;}
            @Override public ServletInputStream getInputStream(){
                ByteArrayInputStream input=new ByteArrayInputStream(body);
                return new ServletInputStream(){
                    @Override public int read(){return input.read();}
                    @Override public int read(byte[] b,int off,int len){return input.read(b,off,len);}
                    @Override public boolean isFinished(){return input.available()==0;}
                    @Override public boolean isReady(){return true;}
                    @Override public void setReadListener(ReadListener listener){throw new UnsupportedOperationException("Async body consumption is not supported");}
                };
            }
            @Override public BufferedReader getReader(){return new BufferedReader(new InputStreamReader(getInputStream(),StandardCharsets.UTF_8));}
        },response);
    }
}
