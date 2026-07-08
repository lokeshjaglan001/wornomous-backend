import { Injectable } from '@nestjs/common';
import { AuthGuard } from '@nestjs/passport';

/** Protects developer-console endpoints (managing keys, orgs). Expects a Bearer JWT. */
@Injectable()
export class JwtAuthGuard extends AuthGuard('jwt') {}
