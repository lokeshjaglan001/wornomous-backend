import { Injectable, Logger } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import Anthropic from '@anthropic-ai/sdk';

export interface Allocation {
  asset: string;
  weightBps: number; // basis points; the allocations should sum to ~10000
}

export interface ParsedIntent {
  action: 'swap' | 'invest';
  amount: string;
  riskTolerance: 'low' | 'moderate' | 'high';
  timeHorizon: 'short' | 'long';
  allocations: Allocation[];
  rationale: string;
  // Present only when the intent names two concrete token addresses — enables the
  // on-chain Execution handoff. Absent for advisory "invest" plans.
  swap?: { tokenIn: `0x${string}`; tokenOut: `0x${string}`; amountIn: string };
}

export const INTENT_PARSER = 'INTENT_PARSER';

export interface IntentParser {
  parse(intentText: string): Promise<ParsedIntent>;
}

const RISK = ['low', 'moderate', 'high'] as const;
const HORIZON = ['short', 'long'] as const;

// JSON schema shared by the forced tool (Anthropic) and validated after both parsers.
const INTENT_SCHEMA = {
  type: 'object',
  properties: {
    action: { type: 'string', enum: ['swap', 'invest'] },
    amount: { type: 'string', description: 'Numeric amount as a string, base units' },
    riskTolerance: { type: 'string', enum: RISK },
    timeHorizon: { type: 'string', enum: HORIZON },
    allocations: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          asset: { type: 'string' },
          weightBps: { type: 'integer', description: 'Weight in basis points (10000 = 100%)' },
        },
        required: ['asset', 'weightBps'],
      },
    },
    rationale: { type: 'string' },
  },
  required: ['action', 'amount', 'riskTolerance', 'timeHorizon', 'allocations', 'rationale'],
} as const;

/**
 * Offline parser — deterministic keyword/regex extraction. Used in dev/test and whenever
 * ANTHROPIC_API_KEY is unset, so the whole strategy path works without the one paid dependency.
 */
@Injectable()
export class HeuristicIntentParser implements IntentParser {
  async parse(intentText: string): Promise<ParsedIntent> {
    const text = intentText.toLowerCase();
    const action: ParsedIntent['action'] = /\b(swap|trade|exchange|sell|buy)\b/.test(text)
      ? 'swap'
      : 'invest';

    const amount = intentText.match(/[\d]+(?:\.\d+)?/)?.[0] ?? '0';

    const riskTolerance: ParsedIntent['riskTolerance'] = /aggressiv|high[- ]?risk|risky/.test(text)
      ? 'high'
      : /conservativ|safe|low[- ]?risk|cautious/.test(text)
        ? 'low'
        : 'moderate';

    const timeHorizon: ParsedIntent['timeHorizon'] = /\b(long|hold|hodl|year)\b/.test(text)
      ? 'long'
      : 'short';

    // "50% ETH", "30 % USDC" → allocations. Fall back to a single 100% bucket.
    const allocations: Allocation[] = [];
    for (const m of intentText.matchAll(/(\d+)\s*%\s*([A-Za-z0-9]{2,10})/g)) {
      allocations.push({ asset: m[2].toUpperCase(), weightBps: Number(m[1]) * 100 });
    }
    if (allocations.length === 0) {
      const asset = intentText.match(/\b([A-Z]{2,6})\b/)?.[1] ?? 'PORTFOLIO';
      allocations.push({ asset, weightBps: 10000 });
    }

    // Two 0x addresses in the text → concrete swap for the Execution handoff.
    const addrs = intentText.match(/0x[a-fA-F0-9]{40}/g);
    const swap =
      action === 'swap' && addrs && addrs.length >= 2
        ? { tokenIn: addrs[0] as `0x${string}`, tokenOut: addrs[1] as `0x${string}`, amountIn: amount }
        : undefined;

    return {
      action,
      amount,
      riskTolerance,
      timeHorizon,
      allocations,
      rationale: `Heuristic parse: ${action} with ${riskTolerance} risk over a ${timeHorizon} horizon.`,
      swap,
    };
  }
}

/**
 * Real parser — Anthropic Claude with a forced tool call for structured JSON. The one paid
 * dependency (pay-per-token). Selected only when ANTHROPIC_API_KEY is set.
 */
@Injectable()
export class AnthropicIntentParser implements IntentParser {
  private readonly logger = new Logger(AnthropicIntentParser.name);
  private readonly client: Anthropic;
  private readonly model: string;

  constructor(config: ConfigService) {
    this.client = new Anthropic({ apiKey: config.get<string>('ANTHROPIC_API_KEY') });
    this.model = config.get<string>('ANTHROPIC_MODEL') ?? 'claude-opus-4-8';
  }

  async parse(intentText: string): Promise<ParsedIntent> {
    const res = await this.client.messages.create({
      model: this.model,
      max_tokens: 1024,
      tools: [
        {
          name: 'record_strategy',
          description: 'Record the structured investment/swap strategy parsed from the user intent.',
          input_schema: INTENT_SCHEMA as unknown as Anthropic.Tool.InputSchema,
        },
      ],
      tool_choice: { type: 'tool', name: 'record_strategy' },
      messages: [
        {
          role: 'user',
          content:
            'Parse this DeFi intent into a structured strategy. Allocations must sum to 10000 bps.\n\n' +
            intentText,
        },
      ],
    });

    const block = res.content.find((b) => b.type === 'tool_use');
    if (!block || block.type !== 'tool_use') {
      throw new Error('Anthropic did not return a tool_use block');
    }
    // Attach any address-based swap the model would not know to build.
    const parsed = block.input as ParsedIntent;
    const addrs = intentText.match(/0x[a-fA-F0-9]{40}/g);
    if (parsed.action === 'swap' && addrs && addrs.length >= 2) {
      parsed.swap = {
        tokenIn: addrs[0] as `0x${string}`,
        tokenOut: addrs[1] as `0x${string}`,
        amountIn: parsed.amount,
      };
    }
    return parsed;
  }
}
