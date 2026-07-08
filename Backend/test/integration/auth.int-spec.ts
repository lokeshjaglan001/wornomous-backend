import { JwtService } from '@nestjs/jwt';
import { PrismaService } from 'src/common/prisma/prisma.service';
import { AuthService } from 'src/modules/auth/auth.service';
import { truncateAuth } from '../db-utils';

// Real Postgres (test DB). Exercises the Prisma repository layer + argon2 hashing for real,
// catching schema/constraint mismatches a mocked unit test cannot.
describe('AuthService (integration, real Postgres)', () => {
  let prisma: PrismaService;
  let service: AuthService;

  beforeAll(() => {
    prisma = new PrismaService();
    service = new AuthService(prisma, new JwtService({ secret: 'test-secret' }));
  });

  beforeEach(() => truncateAuth(prisma));
  afterAll(() => prisma.$disconnect());

  it('registers, then logs in with the same credentials', async () => {
    const reg = await service.register({ email: 'a@b.com', password: 'password1', orgName: 'Acme' });
    expect(reg.developerId).toBeDefined();
    expect(reg.organizationId).toBeDefined();

    const login = await service.login({ email: 'a@b.com', password: 'password1' });
    expect(login.token).toBeTruthy();
  });

  it('enforces the unique-email constraint', async () => {
    await service.register({ email: 'dup@b.com', password: 'password1', orgName: 'A' });
    await expect(
      service.register({ email: 'dup@b.com', password: 'password2', orgName: 'B' }),
    ).rejects.toThrow();
  });

  it('creates a key, validates it, and stamps lastUsedAt', async () => {
    const reg = await service.register({ email: 'k@b.com', password: 'password1', orgName: 'Acme' });
    const created = await service.createApiKey(reg.developerId, {
      organizationId: reg.organizationId,
      name: 'prod',
      scopes: ['portfolio:read'],
    });

    const ctx = await service.validateApiKey(created.key);
    expect(ctx).toMatchObject({
      organizationId: reg.organizationId,
      scopes: ['portfolio:read'],
      tier: 'FREE',
    });

    // lastUsedAt stamp is best-effort/async — allow the microtask to flush.
    await new Promise((r) => setTimeout(r, 50));
    const row = await prisma.apiKey.findUnique({ where: { id: created.id } });
    expect(row?.lastUsedAt).not.toBeNull();
  });

  it('rejects a revoked key', async () => {
    const reg = await service.register({ email: 'r@b.com', password: 'password1', orgName: 'Acme' });
    const created = await service.createApiKey(reg.developerId, {
      organizationId: reg.organizationId,
      name: 'temp',
    });
    await service.revokeApiKey(reg.developerId, created.id);
    expect(await service.validateApiKey(created.key)).toBeNull();
  });

  it('blocks a developer from another org', async () => {
    const a = await service.register({ email: 'a2@b.com', password: 'password1', orgName: 'A' });
    const b = await service.register({ email: 'b2@b.com', password: 'password1', orgName: 'B' });
    await expect(
      service.createApiKey(a.developerId, { organizationId: b.organizationId, name: 'x' }),
    ).rejects.toThrow();
  });
});
