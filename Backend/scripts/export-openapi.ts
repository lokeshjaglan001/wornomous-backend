// Dumps the REAL OpenAPI spec to Frontend/openapi.json for the frontend to consume.
// Reuses the exact DocumentBuilder config from main.ts — no hand-written spec.
import { NestFactory } from '@nestjs/core';
import { DocumentBuilder, SwaggerModule } from '@nestjs/swagger';
import { writeFileSync } from 'fs';
import { AppModule } from '../src/app.module';

async function main() {
  const app = await NestFactory.create(AppModule, { logger: false });
  app.setGlobalPrefix('v1');
  const config = new DocumentBuilder()
    .setTitle('WORNOMOUS API')
    .setDescription('Web3 execution & financial infrastructure — off-chain backend')
    .setVersion('1.0')
    .addBearerAuth()
    .addApiKey({ type: 'apiKey', name: 'x-api-key', in: 'header' }, 'api-key')
    .build();
  const doc = SwaggerModule.createDocument(app, config);
  const out = process.argv[2] ?? '../Frontend/openapi.json';
  writeFileSync(out, JSON.stringify(doc, null, 2));
  console.log(`wrote ${out}: ${Object.keys(doc.paths).length} paths`);
  await app.close();
  process.exit(0);
}
main();
