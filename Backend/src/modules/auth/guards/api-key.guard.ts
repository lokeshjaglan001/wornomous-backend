import { CanActivate, ExecutionContext, Injectable, UnauthorizedException } from '@nestjs/common';
import { Request } from 'express';
import { AuthService, ApiKeyContext } from '../auth.service';

/**
 * Reusable guard for every programmatic endpoint across all modules. Validates the `x-api-key`
 * header (or `Authorization: Bearer wor_...`) and attaches an ApiKeyContext to `req.auth`.
 */
@Injectable()
export class ApiKeyGuard implements CanActivate {
  constructor(private readonly auth: AuthService) {}

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const req = context.switchToHttp().getRequest<Request & { auth?: ApiKeyContext }>();
    const key = extractKey(req);
    if (!key) throw new UnauthorizedException('Missing API key');

    const ctx = await this.auth.validateApiKey(key);
    if (!ctx) throw new UnauthorizedException('Invalid or revoked API key');

    req.auth = ctx;
    return true;
  }
}

function extractKey(req: Request): string | null {
  const header = req.headers['x-api-key'];
  if (typeof header === 'string' && header.length) return header;
  const auth = req.headers.authorization;
  if (auth?.startsWith('Bearer wor_')) return auth.slice('Bearer '.length);
  return null;
}
