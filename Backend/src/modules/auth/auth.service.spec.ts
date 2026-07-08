import {
  ConflictException,
  ForbiddenException,
  NotFoundException,
  UnauthorizedException,
} from '@nestjs/common';
import * as argon2 from 'argon2';
import { AuthService } from './auth.service';
import { generateApiKey } from './api-key.util';

// Minimal typed mock of the Prisma surface AuthService touches.
function mockPrisma() {
  return {
    developer: { findUnique: jest.fn(), create: jest.fn() },
    membership: { findUnique: jest.fn() },
    apiKey: {
      create: jest.fn(),
      findMany: jest.fn(),
      findUnique: jest.fn(),
      update: jest.fn(),
    },
    sessionKey: {
      upsert: jest.fn(),
      findMany: jest.fn(),
      findUnique: jest.fn(),
      update: jest.fn(),
    },
  } as any;
}

describe('AuthService', () => {
  let prisma: ReturnType<typeof mockPrisma>;
  let jwt: { sign: jest.Mock };
  let service: AuthService;

  beforeEach(() => {
    prisma = mockPrisma();
    jwt = { sign: jest.fn().mockReturnValue('signed.jwt.token') };
    service = new AuthService(prisma, jwt as any);
  });

  describe('register', () => {
    it('creates developer + org and returns a token', async () => {
      prisma.developer.findUnique.mockResolvedValue(null);
      prisma.developer.create.mockResolvedValue({
        id: 'dev1',
        email: 'a@b.com',
        memberships: [{ organizationId: 'org1' }],
      });
      const res = await service.register({ email: 'a@b.com', password: 'password1', orgName: 'Acme' });
      expect(res).toEqual({ developerId: 'dev1', organizationId: 'org1', token: 'signed.jwt.token' });
      expect(prisma.developer.create).toHaveBeenCalled();
    });

    it('rejects a duplicate email', async () => {
      prisma.developer.findUnique.mockResolvedValue({ id: 'dev1' });
      await expect(
        service.register({ email: 'a@b.com', password: 'password1', orgName: 'Acme' }),
      ).rejects.toBeInstanceOf(ConflictException);
    });
  });

  describe('login', () => {
    it('returns a token for valid credentials', async () => {
      const passwordHash = await argon2.hash('password1');
      prisma.developer.findUnique.mockResolvedValue({ id: 'dev1', email: 'a@b.com', passwordHash });
      const res = await service.login({ email: 'a@b.com', password: 'password1' });
      expect(res.token).toBe('signed.jwt.token');
    });

    it('rejects unknown email', async () => {
      prisma.developer.findUnique.mockResolvedValue(null);
      await expect(service.login({ email: 'x@y.com', password: 'p' })).rejects.toBeInstanceOf(
        UnauthorizedException,
      );
    });

    it('rejects wrong password', async () => {
      const passwordHash = await argon2.hash('correct');
      prisma.developer.findUnique.mockResolvedValue({ id: 'dev1', email: 'a@b.com', passwordHash });
      await expect(
        service.login({ email: 'a@b.com', password: 'wrong' }),
      ).rejects.toBeInstanceOf(UnauthorizedException);
    });
  });

  describe('createApiKey', () => {
    it('returns plaintext once when caller is a member', async () => {
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.apiKey.create.mockImplementation(({ data }: any) =>
        Promise.resolve({ id: 'key1', name: data.name, scopes: data.scopes }),
      );
      const res = await service.createApiKey('dev1', {
        organizationId: 'org1',
        name: 'prod',
        scopes: ['execution:write'],
      });
      expect(res.key).toMatch(/^wor_[0-9a-f]+_[0-9a-f]+$/);
      expect(res.prefix).toHaveLength(12);
    });

    it('blocks a non-member', async () => {
      prisma.membership.findUnique.mockResolvedValue(null);
      await expect(
        service.createApiKey('dev1', { organizationId: 'org1', name: 'x' }),
      ).rejects.toBeInstanceOf(ForbiddenException);
    });
  });

  describe('listApiKeys', () => {
    it('returns keys for a member', async () => {
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.apiKey.findMany.mockResolvedValue([{ id: 'k1' }]);
      expect(await service.listApiKeys('dev1', 'org1')).toEqual([{ id: 'k1' }]);
    });
  });

  describe('revokeApiKey', () => {
    it('revokes an existing key', async () => {
      prisma.apiKey.findUnique.mockResolvedValue({ id: 'k1', organizationId: 'org1', revokedAt: null });
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.apiKey.update.mockResolvedValue({});
      expect(await service.revokeApiKey('dev1', 'k1')).toEqual({ id: 'k1', revoked: true });
    });

    it('404s on unknown key', async () => {
      prisma.apiKey.findUnique.mockResolvedValue(null);
      await expect(service.revokeApiKey('dev1', 'k1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });

  describe('validateApiKey', () => {
    it('returns null for malformed input', async () => {
      expect(await service.validateApiKey('garbage')).toBeNull();
    });

    it('returns null for an unknown prefix', async () => {
      prisma.apiKey.findUnique.mockResolvedValue(null);
      expect(await service.validateApiKey('wor_aaaa_bbbb')).toBeNull();
    });

    it('returns null for a revoked key', async () => {
      const { plaintext, prefix, secret } = generateApiKey();
      prisma.apiKey.findUnique.mockResolvedValue({
        id: 'k1',
        prefix,
        keyHash: await argon2.hash(secret),
        revokedAt: new Date(),
        organizationId: 'org1',
        scopes: [],
        organization: { tier: 'FREE' },
      });
      expect(await service.validateApiKey(plaintext)).toBeNull();
    });

    it('returns null for a wrong secret', async () => {
      const { prefix } = generateApiKey();
      prisma.apiKey.findUnique.mockResolvedValue({
        id: 'k1',
        prefix,
        keyHash: await argon2.hash('the-real-secret'),
        revokedAt: null,
        organizationId: 'org1',
        scopes: [],
        organization: { tier: 'FREE' },
      });
      expect(await service.validateApiKey(`wor_${prefix}_wrongsecret`)).toBeNull();
    });

    it('returns the context for a valid key and stamps lastUsedAt', async () => {
      const { plaintext, prefix, secret } = generateApiKey();
      prisma.apiKey.findUnique.mockResolvedValue({
        id: 'k1',
        prefix,
        keyHash: await argon2.hash(secret),
        revokedAt: null,
        organizationId: 'org1',
        scopes: ['execution:write'],
        organization: { tier: 'GROWTH' },
      });
      prisma.apiKey.update.mockResolvedValue({});
      const ctx = await service.validateApiKey(plaintext);
      expect(ctx).toEqual({
        keyId: 'k1',
        organizationId: 'org1',
        scopes: ['execution:write'],
        tier: 'GROWTH',
      });
      expect(prisma.apiKey.update).toHaveBeenCalledWith({
        where: { id: 'k1' },
        data: { lastUsedAt: expect.any(Date) },
      });
    });
  });

  describe('session keys', () => {
    it('upserts a session key for a member', async () => {
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.sessionKey.upsert.mockResolvedValue({ id: 'sk1' });
      const res = await service.createSessionKey('dev1', {
        organizationId: 'org1',
        publicAddress: '0xabc',
        validUntil: '2026-12-31T00:00:00Z',
        allowedSelectors: ['0x12345678'],
      });
      expect(res).toEqual({ id: 'sk1' });
    });

    it('lists session keys for a member', async () => {
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.sessionKey.findMany.mockResolvedValue([{ id: 'sk1' }]);
      expect(await service.listSessionKeys('dev1', 'org1')).toEqual([{ id: 'sk1' }]);
    });

    it('revokes a session key', async () => {
      prisma.sessionKey.findUnique.mockResolvedValue({ id: 'sk1', organizationId: 'org1', revokedAt: null });
      prisma.membership.findUnique.mockResolvedValue({ id: 'm1' });
      prisma.sessionKey.update.mockResolvedValue({});
      expect(await service.revokeSessionKey('dev1', 'sk1')).toEqual({ id: 'sk1', revoked: true });
    });

    it('404s revoking an unknown session key', async () => {
      prisma.sessionKey.findUnique.mockResolvedValue(null);
      await expect(service.revokeSessionKey('dev1', 'sk1')).rejects.toBeInstanceOf(NotFoundException);
    });
  });
});
