import {
  Body,
  Controller,
  Delete,
  Get,
  Param,
  Post,
  Query,
  Req,
  Res,
  UseGuards,
} from '@nestjs/common';
import { ApiBearerAuth, ApiOperation, ApiTags } from '@nestjs/swagger';
import { Request, Response } from 'express';
import { ApiKeyContext, AuthService } from './auth.service';
import { JwtAuthGuard } from './guards/jwt-auth.guard';
import { ApiKeyGuard } from './guards/api-key.guard';
import {
  CreateApiKeyDto,
  CreateSessionKeyDto,
  LoginDto,
  RegisterDto,
} from './dto/auth.dto';

type JwtReq = Request & { user: { developerId: string; email: string } };
type ApiKeyReq = Request & { auth: ApiKeyContext };

const COOKIE_MAX_AGE = 60 * 60 * 1000; // 1 hour in ms

@ApiTags('auth')
@Controller('auth')
export class AuthController {
  constructor(private readonly auth: AuthService) {}

  @Post('register')
  @ApiOperation({ summary: 'Register a developer + organization, returns a JWT' })
  async register(@Body() dto: RegisterDto, @Res({ passthrough: true }) res: Response) {
    const result = await this.auth.register(dto);
    res.cookie('token', result.token, {
      httpOnly: true,
      secure: process.env.NODE_ENV === 'production',
      sameSite: 'lax',
      maxAge: COOKIE_MAX_AGE,
      path: '/',
    });
    return result;
  }

  @Post('login')
  @ApiOperation({ summary: 'Log in, returns a JWT' })
  async login(@Body() dto: LoginDto, @Res({ passthrough: true }) res: Response) {
    const result = await this.auth.login(dto);
    res.cookie('token', result.token, {
      httpOnly: true,
      secure: process.env.NODE_ENV === 'production',
      sameSite: 'lax',
      maxAge: COOKIE_MAX_AGE,
      path: '/',
    });
    return result;
  }

  @Post('logout')
  @ApiOperation({ summary: 'Clear the session cookie' })
  logout(@Res({ passthrough: true }) res: Response) {
    res.clearCookie('token', { path: '/' });
    return { ok: true };
  }

  @Get('me')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'Return the developer profile and organizations' })
  async getProfile(@Req() req: JwtReq) {
    const memberships = await this.auth.listMemberships(req.user.developerId);
    return { developerId: req.user.developerId, email: req.user.email, memberships };
  }

  @Get('whoami')
  @UseGuards(ApiKeyGuard)
  @ApiOperation({ summary: 'Resolve the org/scopes/tier for the presented API key' })
  whoami(@Req() req: ApiKeyReq) {
    return req.auth;
  }

  @Post('api-keys')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'Create an API key (plaintext returned once)' })
  createApiKey(@Req() req: JwtReq, @Body() dto: CreateApiKeyDto) {
    return this.auth.createApiKey(req.user.developerId, dto);
  }

  @Get('api-keys')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'List active API keys for an organization' })
  listApiKeys(@Req() req: JwtReq, @Query('organizationId') organizationId: string) {
    return this.auth.listApiKeys(req.user.developerId, organizationId);
  }

  @Delete('api-keys/:id')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'Revoke an API key' })
  revokeApiKey(@Req() req: JwtReq, @Param('id') id: string) {
    return this.auth.revokeApiKey(req.user.developerId, id);
  }

  @Post('session-keys')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'Register/refresh an off-chain session-key record' })
  createSessionKey(@Req() req: JwtReq, @Body() dto: CreateSessionKeyDto) {
    return this.auth.createSessionKey(req.user.developerId, dto);
  }

  @Get('session-keys')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'List active session keys for an organization' })
  listSessionKeys(@Req() req: JwtReq, @Query('organizationId') organizationId: string) {
    return this.auth.listSessionKeys(req.user.developerId, organizationId);
  }

  @Delete('session-keys/:id')
  @UseGuards(JwtAuthGuard)
  @ApiBearerAuth()
  @ApiOperation({ summary: 'Revoke a session key' })
  revokeSessionKey(@Req() req: JwtReq, @Param('id') id: string) {
    return this.auth.revokeSessionKey(req.user.developerId, id);
  }
}
