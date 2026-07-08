import { Module } from '@nestjs/common';
import { ConfigService } from '@nestjs/config';
import { AuthModule } from '../auth/auth.module';
import { RiskModule } from '../risk/risk.module';
import { ExecutionModule } from '../execution/execution.module';
import { AiService } from './ai.service';
import { AiController } from './ai.controller';
import {
  AnthropicIntentParser,
  HeuristicIntentParser,
  INTENT_PARSER,
  IntentParser,
} from './intent-parser';

@Module({
  imports: [AuthModule, RiskModule, ExecutionModule],
  controllers: [AiController],
  providers: [
    AiService,
    {
      // Real Anthropic parser (the one paid dep) when a key is set; offline heuristic otherwise.
      provide: INTENT_PARSER,
      inject: [ConfigService],
      useFactory: (config: ConfigService): IntentParser =>
        config.get<string>('ANTHROPIC_API_KEY')
          ? new AnthropicIntentParser(config)
          : new HeuristicIntentParser(),
    },
  ],
  exports: [AiService],
})
export class AiModule {}
