package lab.observability;

import java.lang.management.ManagementFactory;
import java.util.regex.Pattern;

import io.micrometer.prometheusmetrics.PrometheusMeterRegistry;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.autoconfigure.web.servlet.AutoConfigureMockMvc;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.autoconfigure.actuate.observability.AutoConfigureObservability;
import org.springframework.test.web.servlet.MockMvc;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.content;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;
import static org.hamcrest.Matchers.matchesPattern;

@SpringBootTest(properties = "management.otlp.tracing.export.enabled=false")
@AutoConfigureMockMvc
@AutoConfigureObservability
class DemoApplicationTest {
    private static final Pattern HEAP_USED = heapMetric("used");
    private static final Pattern HEAP_MAX = heapMetric("max");
    @Autowired MockMvc mvc;
    @Autowired PrometheusMeterRegistry metrics;

    @Test
    void exposesTelemetryAndExercisesHeapThreshold() throws Exception {
        mvc.perform(get("/work"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.traceId", matchesPattern("[0-9a-f]{32}")));
        scrape();
        double normal = heapPercent();
        assertThat(normal).isLessThan(80);

        mvc.perform(post("/demo/heap/fill"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.retainedBytes").value(220200960));
        double high = heapPercent();
        assertThat(high).isGreaterThan(80);

        mvc.perform(post("/demo/heap/release"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.retainedBytes").value(0));
        double recovered = heapPercent();
        assertThat(recovered).isLessThan(80);
        assertThat(metrics.scrape()).contains("jvm_gc_pause_seconds_count");
        System.out.printf(java.util.Locale.ROOT,
                "Micrometer heap: baseline %.2f%%, loaded %.2f%%, recovered %.2f%%%n",
                normal, high, recovered);
    }

    private void scrape() throws Exception {
        mvc.perform(get("/actuator/prometheus"))
                .andExpect(status().isOk())
                .andExpect(content().string(org.hamcrest.Matchers.allOf(
                        org.hamcrest.Matchers.containsString("jvm_memory_used_bytes"),
                        org.hamcrest.Matchers.containsString("process_cpu_usage"),
                        org.hamcrest.Matchers.containsString("application=\"jvm-demo\""))));
    }

    private double heapPercent() {
        String scrape = metrics.scrape();
        double max = sum(scrape, HEAP_MAX, true);
        assertThat(max).isEqualTo(ManagementFactory.getMemoryMXBean().getHeapMemoryUsage().getMax());
        return 100 * sum(scrape, HEAP_USED, false) / max;
    }

    private static double sum(String scrape, Pattern metric, boolean positiveOnly) {
        return metric.matcher(scrape).results()
                .mapToDouble(match -> Double.parseDouble(match.group(1)))
                .filter(value -> !positiveOnly || value > 0)
                .sum();
    }

    private static Pattern heapMetric(String kind) {
        return Pattern.compile("^jvm_memory_" + kind + "_bytes\\{[^}]*area=\"heap\"[^}]*} ([^\\s]+)$",
                Pattern.MULTILINE);
    }
}
