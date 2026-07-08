import { ArgumentsHost, Catch, ExceptionFilter, HttpException, Logger } from '@nestjs/common';
import { Response } from 'express';
import { BaseError } from 'viem';

/**
 * Any viem chain error (revert, RPC failure, bad address) is an upstream failure, not a bug in our
 * request handling — surface it as a clean 502 with the revert reason instead of a raw 500. Mirrors
 * the manual try/catch in createMarket, but covers every route (buy/resolve/claim/reads) in one place.
 */
@Catch(BaseError)
export class ChainErrorFilter implements ExceptionFilter {
  private readonly logger = new Logger(ChainErrorFilter.name);

  catch(err: BaseError, host: ArgumentsHost) {
    // Let already-mapped HttpExceptions pass through untouched.
    if (err instanceof HttpException) throw err;
    const res = host.switchToHttp().getResponse<Response>();
    const reason = (err.shortMessage || err.message).split('\n')[0].slice(0, 300);
    this.logger.warn(`chain call failed: ${reason}`);
    res.status(502).json({ message: `On-chain call failed: ${reason}`, error: 'Bad Gateway', statusCode: 502 });
  }
}
