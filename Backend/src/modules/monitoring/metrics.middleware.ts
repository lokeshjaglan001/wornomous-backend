import { Injectable, NestMiddleware } from '@nestjs/common';
import { NextFunction, Request, Response } from 'express';
import { MetricsService } from './metrics.service';

/**
 * Records count + latency for every HTTP response. A middleware (not a Nest interceptor) because
 * guards and pipes run before interceptors — interceptor-based metrics silently miss every 401/403
 * guard rejection and every 400 validation failure. res 'finish' fires after routing, so req.route
 * is populated (matched routes) and captures the real status code for all responses.
 */
@Injectable()
export class MetricsMiddleware implements NestMiddleware {
  constructor(private readonly metrics: MetricsService) {}

  use(req: Request & { route?: { path?: string } }, res: Response, next: NextFunction) {
    const start = process.hrtime.bigint();
    res.on('finish', () => {
      const seconds = Number(process.hrtime.bigint() - start) / 1e9;
      // route pattern (e.g. /ai/strategy/:id) bounds label cardinality; unmatched = 404s.
      const route = req.route?.path ?? 'unmatched';
      this.metrics.observe(req.method, route, res.statusCode, seconds);
    });
    next();
  }
}
