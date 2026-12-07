package lab.observability;

import java.lang.management.ManagementFactory;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.zip.CRC32;

import io.micrometer.observation.Observation;
import io.micrometer.observation.ObservationRegistry;
import io.micrometer.tracing.Tracer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
class DemoController {
    private static final Logger log = LoggerFactory.getLogger(DemoController.class);
    private static final int CHUNK_BYTES = 32 * 1024;
    private static final int TARGET_CHUNKS = 210 * 1024 * 1024 / CHUNK_BYTES;
    private final List<byte[]> retained = new ArrayList<>();
    private final ObservationRegistry observations;
    private final Tracer tracer;

    DemoController(ObservationRegistry observations, Tracer tracer) {
        this.observations = observations;
        this.tracer = tracer;
    }

    @GetMapping("/work")
    Map<String, Object> work() {
        var requestSpan = tracer.currentSpan();
        return Observation.createNotStarted("demo.work", observations).observe(() -> {
            var checksum = new CRC32();
            var payload = new byte[128 * 1024];
            for (int step = 0; step < 24; step++) {
                payload[step] = (byte) step;
                checksum.update(payload);
            }
            log.info("demo.work completed checksum={}", checksum.getValue());
            return Map.of("checksum", checksum.getValue(),
                    "traceId", requestSpan == null ? "" : requestSpan.context().traceId());
        });
    }

    @PostMapping("/demo/heap/fill")
    synchronized Map<String, Object> fill() {
        while (retained.size() < TARGET_CHUNKS) {
            var chunk = new byte[CHUNK_BYTES];
            chunk[0] = 1;
            retained.add(chunk);
        }
        log.warn("Heap test retained {} MiB", 210);
        return heap();
    }

    @PostMapping("/demo/heap/release")
    synchronized Map<String, Object> release() {
        retained.clear();
        // Forces a prompt recovery sample during this laboratory exercise.
        System.gc();
        log.info("Heap test released retained blocks");
        return heap();
    }

    private Map<String, Object> heap() {
        var usage = ManagementFactory.getMemoryMXBean().getHeapMemoryUsage();
        return Map.of("retainedBytes", (long) retained.size() * CHUNK_BYTES,
                "heapUsedBytes", usage.getUsed(), "heapMaxBytes", usage.getMax(),
                "heapUsedPercent", 100.0 * usage.getUsed() / usage.getMax());
    }
}
