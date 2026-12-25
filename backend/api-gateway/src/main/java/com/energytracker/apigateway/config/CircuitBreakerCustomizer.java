package com.energytracker.apigateway.config;

import java.time.Duration;

import io.github.resilience4j.circuitbreaker.CircuitBreakerConfig;
import io.github.resilience4j.timelimiter.TimeLimiterConfig;

import org.springframework.cloud.circuitbreaker.resilience4j.Resilience4JCircuitBreakerFactory;
import org.springframework.cloud.circuitbreaker.resilience4j.Resilience4JConfigBuilder;
import org.springframework.cloud.client.circuitbreaker.Customizer;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

@Configuration
public class CircuitBreakerCustomizer {

        @Bean
        public Customizer<Resilience4JCircuitBreakerFactory> defaultTimeLimiter() {
                return factory -> factory.configureDefault(id -> new Resilience4JConfigBuilder(id)
                                .timeLimiterConfig(TimeLimiterConfig.custom()
                                                .timeoutDuration(Duration.ofSeconds(10))
                                                .build())
                                .circuitBreakerConfig(CircuitBreakerConfig.ofDefaults())
                                .build());
        }
}
