import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import request from 'supertest';
import { AppModule } from 'src/app.module';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { truncateAuth } from '../db-utils';

// Full HTTP surface, exactly as an external developer hits it.
describe('Auth (e2e)', () => {
  let app: INestApplication;
  let prisma: PrismaService;

  beforeAll(async () => {
    const moduleRef = await Test.createTestingModule({ imports: [AppModule] }).compile();
    app = moduleRef.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({ whitelist: true, transform: true }));
    app.setGlobalPrefix('v1');
    await app.init();
    prisma = app.get(PrismaService);
  });

  beforeEach(() => truncateAuth(prisma));
  afterAll(() => app.close());

  const server = () => app.getHttpServer();

  it('rejects registration with an invalid body (validation)', async () => {
    await request(server())
      .post('/v1/auth/register')
      .send({ email: 'not-an-email', password: 'x', orgName: '' })
      .expect(400);
  });

  it('runs the full lifecycle: register → create key → whoami → revoke → blocked', async () => {
    const reg = await request(server())
      .post('/v1/auth/register')
      .send({ email: 'dev@acme.com', password: 'password1', orgName: 'Acme' })
      .expect(201);
    const { token, organizationId } = reg.body;
    expect(token).toBeTruthy();

    const keyRes = await request(server())
      .post('/v1/auth/api-keys')
      .set('Authorization', `Bearer ${token}`)
      .send({ organizationId, name: 'prod', scopes: ['execution:write'] })
      .expect(201);
    const apiKey = keyRes.body.key;
    expect(apiKey).toMatch(/^wor_/);

    const who = await request(server())
      .get('/v1/auth/whoami')
      .set('x-api-key', apiKey)
      .expect(200);
    expect(who.body).toMatchObject({ organizationId, scopes: ['execution:write'], tier: 'FREE' });

    await request(server())
      .delete(`/v1/auth/api-keys/${keyRes.body.id}`)
      .set('Authorization', `Bearer ${token}`)
      .expect(200);

    await request(server()).get('/v1/auth/whoami').set('x-api-key', apiKey).expect(401);
  });

  it('rejects whoami without a key', async () => {
    await request(server()).get('/v1/auth/whoami').expect(401);
  });

  it('rejects login with wrong password', async () => {
    await request(server())
      .post('/v1/auth/register')
      .send({ email: 'l@acme.com', password: 'password1', orgName: 'Acme' })
      .expect(201);
    await request(server())
      .post('/v1/auth/login')
      .send({ email: 'l@acme.com', password: 'nope' })
      .expect(401);
  });
});
