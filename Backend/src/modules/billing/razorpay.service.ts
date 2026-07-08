import { BadRequestException, Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { createHmac, timingSafeEqual } from 'node:crypto';

/**
 * Minimal Razorpay client: create an Order (server-side) and verify the checkout signature. Uses the
 * REST API directly (Basic auth) + HMAC verification — no SDK, no native deps. Signature check is the
 * official formula: HMAC-SHA256(`${orderId}|${paymentId}`, keySecret) === razorpay_signature.
 */
@Injectable()
export class RazorpayService {
  private readonly logger = new Logger(RazorpayService.name);
  private readonly keyId: string;
  private readonly keySecret: string;

  constructor(config: ConfigService) {
    this.keyId = config.get<string>('RAZORPAY_KEY_ID', '');
    this.keySecret = config.get<string>('RAZORPAY_KEY_SECRET', '');
  }

  get configured(): boolean {
    return !!this.keyId && !!this.keySecret;
  }

  get publicKeyId(): string {
    return this.keyId;
  }

  /** Create a Razorpay order. `amountCents` is the smallest currency unit (USD cents). */
  async createOrder(amountCents: number, receipt: string, notes: Record<string, string> = {}) {
    if (!this.configured) throw new BadRequestException('Razorpay is not configured (RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET)');
    const auth = Buffer.from(`${this.keyId}:${this.keySecret}`).toString('base64');
    const res = await fetch('https://api.razorpay.com/v1/orders', {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: `Basic ${auth}` },
      body: JSON.stringify({ amount: amountCents, currency: 'USD', receipt, notes }),
    });
    const data = (await res.json()) as { id?: string; error?: { description?: string } };
    if (!res.ok || !data.id) {
      this.logger.warn(`Razorpay order create failed: ${JSON.stringify(data)}`);
      throw new BadRequestException(`Razorpay order failed: ${data.error?.description ?? res.statusText}`);
    }
    return { orderId: data.id, keyId: this.keyId };
  }

  /** Verify the checkout callback. Returns true only if the signature matches. */
  verifySignature(orderId: string, paymentId: string, signature: string): boolean {
    if (!this.configured) return false;
    const expected = createHmac('sha256', this.keySecret).update(`${orderId}|${paymentId}`).digest('hex');
    const a = Buffer.from(expected);
    const b = Buffer.from(signature);
    return a.length === b.length && timingSafeEqual(a, b);
  }
}
