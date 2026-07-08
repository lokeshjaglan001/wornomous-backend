import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  NotFoundException,
  UnauthorizedException,
} from '@nestjs/common';
import { JwtService } from '@nestjs/jwt';
import * as argon2 from 'argon2';
import { OrgTier } from '@prisma/client';
import { PrismaService } from '../../common/prisma/prisma.service';
import { generateApiKey, parseApiKey } from './api-key.util';
import {
  CreateApiKeyDto,
  CreateSessionKeyDto,
  LoginDto,
  RegisterDto,
} from './dto/auth.dto';

export interface ApiKeyContext {
  keyId: string;
  organizationId: string;
  scopes: string[];
  tier: OrgTier;
}

@Injectable()
export class AuthService {
  constructor(
    private readonly prisma: PrismaService,
    private readonly jwt: JwtService,
  ) {}

  async register(dto: RegisterDto) {
    const existing = await this.prisma.developer.findUnique({ where: { email: dto.email } });
    if (existing) throw new ConflictException('Email already registered');

    const passwordHash = await argon2.hash(dto.password);
    const developer = await this.prisma.developer.create({
      data: {
        email: dto.email,
        passwordHash,
        memberships: {
          create: {
            role: 'OWNER',
            organization: { create: { name: dto.orgName } },
          },
        },
      },
      include: { memberships: true },
    });

    return {
      developerId: developer.id,
      organizationId: developer.memberships[0].organizationId,
      token: this.signToken(developer.id, developer.email),
    };
  }

  async login(dto: LoginDto) {
    const developer = await this.prisma.developer.findUnique({
      where: { email: dto.email },
      include: { memberships: true },
    });
    if (!developer || !(await argon2.verify(developer.passwordHash, dto.password))) {
      throw new UnauthorizedException('Invalid credentials');
    }
    return {
      organizationId: developer.memberships[0]?.organizationId ?? null,
      token: this.signToken(developer.id, developer.email),
    };
  }

  private signToken(developerId: string, email: string): string {
    return this.jwt.sign({ sub: developerId, email });
  }

  async createApiKey(developerId: string, dto: CreateApiKeyDto) {
    await this.assertMembership(developerId, dto.organizationId);
    const { plaintext, prefix, secret } = generateApiKey();
    const keyHash = await argon2.hash(secret);
    const record = await this.prisma.apiKey.create({
      data: {
        organizationId: dto.organizationId,
        name: dto.name,
        prefix,
        keyHash,
        scopes: dto.scopes ?? [],
      },
    });
    // Plaintext returned exactly once — never stored.
    return { id: record.id, name: record.name, prefix, key: plaintext, scopes: record.scopes };
  }

  async listApiKeys(developerId: string, organizationId: string) {
    await this.assertMembership(developerId, organizationId);
    const keys = await this.prisma.apiKey.findMany({
      where: { organizationId, revokedAt: null },
      select: {
        id: true,
        name: true,
        prefix: true,
        scopes: true,
        createdAt: true,
        lastUsedAt: true,
      },
    });
    return keys;
  }

  async revokeApiKey(developerId: string, keyId: string) {
    const key = await this.prisma.apiKey.findUnique({ where: { id: keyId } });
    if (!key || key.revokedAt) throw new NotFoundException('API key not found');
    await this.assertMembership(developerId, key.organizationId);
    await this.prisma.apiKey.update({ where: { id: keyId }, data: { revokedAt: new Date() } });
    return { id: keyId, revoked: true };
  }

  /** Used by ApiKeyGuard on every programmatic request. Returns null on any failure. */
  async validateApiKey(key: string): Promise<ApiKeyContext | null> {
    const parsed = parseApiKey(key);
    if (!parsed) return null;

    const record = await this.prisma.apiKey.findUnique({
      where: { prefix: parsed.prefix },
      include: { organization: true },
    });
    if (!record || record.revokedAt) return null;
    if (!(await argon2.verify(record.keyHash, parsed.secret))) return null;

    // Best-effort usage stamp; failure must not block the request.
    this.prisma.apiKey
      .update({ where: { id: record.id }, data: { lastUsedAt: new Date() } })
      .catch(() => undefined);

    return {
      keyId: record.id,
      organizationId: record.organizationId,
      scopes: record.scopes,
      tier: record.organization.tier,
    };
  }

  async createSessionKey(developerId: string, dto: CreateSessionKeyDto) {
    await this.assertMembership(developerId, dto.organizationId);
    return this.prisma.sessionKey.upsert({
      where: {
        organizationId_publicAddress: {
          organizationId: dto.organizationId,
          publicAddress: dto.publicAddress,
        },
      },
      create: {
        organizationId: dto.organizationId,
        publicAddress: dto.publicAddress,
        validUntil: new Date(dto.validUntil),
        allowedSelectors: dto.allowedSelectors ?? [],
      },
      update: {
        validUntil: new Date(dto.validUntil),
        allowedSelectors: dto.allowedSelectors ?? [],
        revokedAt: null,
      },
    });
  }

  async listSessionKeys(developerId: string, organizationId: string) {
    await this.assertMembership(developerId, organizationId);
    return this.prisma.sessionKey.findMany({ where: { organizationId, revokedAt: null } });
  }

  async revokeSessionKey(developerId: string, id: string) {
    const sk = await this.prisma.sessionKey.findUnique({ where: { id } });
    if (!sk || sk.revokedAt) throw new NotFoundException('Session key not found');
    await this.assertMembership(developerId, sk.organizationId);
    await this.prisma.sessionKey.update({ where: { id }, data: { revokedAt: new Date() } });
    return { id, revoked: true };
  }

  async listMemberships(developerId: string) {
    return this.prisma.membership.findMany({
      where: { developerId },
      select: { organizationId: true, role: true },
    });
  }

  private async assertMembership(developerId: string, organizationId: string) {
    if (!organizationId) throw new BadRequestException('organizationId is required');
    const member = await this.prisma.membership.findUnique({
      where: { developerId_organizationId: { developerId, organizationId } },
    });
    if (!member) throw new ForbiddenException('Not a member of this organization');
    return member;
  }
}
