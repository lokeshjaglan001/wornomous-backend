import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import {
  IsArray,
  IsEmail,
  IsISO8601,
  IsOptional,
  IsString,
  MinLength,
} from 'class-validator';

export class RegisterDto {
  @ApiProperty({ example: 'dev@example.com' })
  @IsEmail()
  email: string;

  @ApiProperty({ example: 'sup3r-secret-pw', minLength: 8 })
  @IsString()
  @MinLength(8)
  password: string;

  @ApiProperty({ example: 'Acme Labs' })
  @IsString()
  @MinLength(1)
  orgName: string;
}

export class LoginDto {
  @ApiProperty({ example: 'dev@example.com' })
  @IsEmail()
  email: string;

  @ApiProperty()
  @IsString()
  password: string;
}

export class CreateApiKeyDto {
  @ApiProperty()
  @IsString()
  organizationId: string;

  @ApiProperty({ example: 'production-key' })
  @IsString()
  @MinLength(1)
  name: string;

  @ApiPropertyOptional({ type: [String], example: ['execution:write', 'portfolio:read'] })
  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  scopes?: string[];
}

export class CreateSessionKeyDto {
  @ApiProperty()
  @IsString()
  organizationId: string;

  @ApiProperty({ example: '0x1234...', description: 'On-chain session key address' })
  @IsString()
  publicAddress: string;

  @ApiProperty({ example: '2026-12-31T00:00:00Z' })
  @IsISO8601()
  validUntil: string;

  @ApiPropertyOptional({ type: [String], description: '4-byte selectors this key may call' })
  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  allowedSelectors?: string[];
}
