import { CallHandler, ExecutionContext, Injectable, NestInterceptor } from '@nestjs/common';
import { Observable } from 'rxjs';
import { Request } from 'express';
import { ApiKeyContext } from '../auth/auth.service';
import { BillingService, UsageCategory } from './billing.service';

/**
 * Meters every API-key-authenticated request (and enforces the tier quota) before the handler runs.
 * Unauthenticated routes (register/login) are not metered. Guards run before interceptors, so
 * req.auth is already populated for guarded routes.
 */
@Injectable()
export class BillingInterceptor implements NestInterceptor {
  constructor(private readonly billing: BillingService) {}

  async intercept(context: ExecutionContext, next: CallHandler): Promise<Observable<unknown>> {
    const req = context.switchToHttp().getRequest<Request & { auth?: ApiKeyContext }>();
    const auth = req.auth;
    if (auth) {
      await this.billing.enforceAndMeter(auth.organizationId, auth.tier, classify(req));
      // Per-key breakdown for the dashboard; best-effort, must not fail the request.
      this.billing.meterKey(auth.keyId).catch(() => undefined);
    }
    return next.handle();
  }
}

// On-chain-executing endpoints count as EXECUTION (heavier billable unit) in addition to the API call.
function classify(req: Request): UsageCategory {
  if (req.method !== 'POST') return 'API';
  const path = req.path;
  const isExec =
    path.includes('/execution/swap') ||
    /\/prediction\/markets(\/[^/]+\/(buy|resolve|claim))?$/.test(path);
  return isExec ? 'EXECUTION' : 'API';
}
