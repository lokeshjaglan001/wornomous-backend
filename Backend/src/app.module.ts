import { Module } from '@nestjs/common';
import { ConfigModule } from '@nestjs/config';
import { LoggerModule } from 'nestjs-pino';
import { PrismaModule } from './common/prisma/prisma.module';
import { ContractsModule } from './common/contracts/contracts.module';
import { HealthModule } from './health/health.module';
import { AuthModule } from './modules/auth/auth.module';
import { IndexingModule } from './modules/indexing/indexing.module';
import { RoutingModule } from './modules/routing/routing.module';
import { ExecutionModule } from './modules/execution/execution.module';
import { PortfolioModule } from './modules/portfolio/portfolio.module';
import { RiskModule } from './modules/risk/risk.module';
import { AnalyticsModule } from './modules/analytics/analytics.module';
import { PredictionModule } from './modules/prediction/prediction.module';
import { BillingModule } from './modules/billing/billing.module';
import { WebhooksModule } from './modules/webhooks/webhooks.module';
import { AiModule } from './modules/ai-orchestration/ai.module';
import { MonitoringModule } from './modules/monitoring/monitoring.module';

@Module({
  imports: [
    ConfigModule.forRoot({ isGlobal: true }),
    LoggerModule.forRoot({
      pinoHttp: {
        transport: process.env.NODE_ENV === 'development' ? { target: 'pino-pretty' } : undefined,
        autoLogging: process.env.NODE_ENV !== 'test',
        enabled: process.env.NODE_ENV !== 'test' || process.env.__DEBUG_LOG === '1',
      },
    }),
    PrismaModule,
    ContractsModule,
    HealthModule,
    AuthModule,
    IndexingModule,
    RoutingModule,
    ExecutionModule,
    PortfolioModule,
    RiskModule,
    AnalyticsModule,
    PredictionModule,
    BillingModule,
    WebhooksModule,
    AiModule,
    MonitoringModule,
  ],
})
export class AppModule {}
