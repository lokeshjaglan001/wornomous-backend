import { MetricsService } from './metrics.service';

describe('MetricsService', () => {
  it('records http metrics and renders them in Prometheus text format', async () => {
    const svc = new MetricsService();
    svc.observe('GET', '/ai/strategy/:id', 200, 0.042);
    svc.observe('GET', '/ai/strategy/:id', 200, 0.1);
    svc.observe('POST', '/execution/swap', 500, 1.2);

    const text = await svc.render();
    expect(text).toContain('http_requests_total{method="GET",route="/ai/strategy/:id",status="200"} 2');
    expect(text).toContain('http_requests_total{method="POST",route="/execution/swap",status="500"} 1');
    // Default process metrics present too.
    expect(text).toContain('process_cpu_user_seconds_total');
    expect(text).toContain('http_request_duration_seconds_bucket');
  });

  it('keeps separate registries per instance (no global collision)', () => {
    // Constructing twice must not throw "already registered".
    expect(() => {
      new MetricsService();
      new MetricsService();
    }).not.toThrow();
  });
});
