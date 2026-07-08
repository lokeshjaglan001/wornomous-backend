import { NestFactory } from '@nestjs/core';
import { ValidationPipe } from '@nestjs/common';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import { Logger } from 'nestjs-pino';
import cookieParser from 'cookie-parser';
import { AppModule } from './app.module';

async function bootstrap() {
  const app = await NestFactory.create(AppModule, { bufferLogs: true });
  app.useLogger(app.get(Logger));
  app.use(cookieParser());
  app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
  app.setGlobalPrefix('v1');

  // Allow browser clients (the frontend) to call the API. CORS_ORIGINS is a comma-separated
  // allowlist; unset → reflect any origin (dev only). x-api-key + Authorization headers permitted.
  const origins = process.env.CORS_ORIGINS?.split(',').map((o) => o.trim());
  app.enableCors({
    origin: origins && origins.length ? origins : true,
    credentials: true,
    allowedHeaders: ['content-type', 'authorization', 'x-api-key'],
  });

  const config = new DocumentBuilder()
    .setTitle('WORNOMOUS API')
    .setDescription('Web3 execution & financial infrastructure — off-chain backend')
    .setVersion('1.0')
    .addBearerAuth()
    .addApiKey({ type: 'apiKey', name: 'x-api-key', in: 'header' }, 'api-key')
    .build();
  SwaggerModule.setup('docs', app, SwaggerModule.createDocument(app, config));

  await app.listen(process.env.PORT ?? 3000);
}
bootstrap();
