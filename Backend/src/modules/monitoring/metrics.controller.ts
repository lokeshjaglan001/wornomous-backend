import { Controller, Get, Header } from '@nestjs/common';
import { ApiOperation, ApiTags } from '@nestjs/swagger';
import { register } from 'prom-client';
import { MetricsService } from './metrics.service';

@ApiTags('monitoring')
@Controller('metrics')
export class MetricsController {
  constructor(private readonly metrics: MetricsService) {}

  // Prometheus scrape target. Unauthenticated by design — restrict at the network layer (scrape
  // from inside the cluster only), same as a standard /metrics endpoint.
  @Get()
  @Header('Content-Type', register.contentType)
  @ApiOperation({ summary: 'Prometheus metrics (text exposition format)' })
  metricsEndpoint() {
    return this.metrics.render();
  }
}
