import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { IsArray, IsObject, IsOptional, IsString, IsUrl, MinLength } from 'class-validator';

export class CreateEndpointDto {
  @ApiProperty({ example: 'https://app.example.com/hooks/WORNOMOUS' })
  @IsUrl({ require_tld: false })
  url: string;

  @ApiPropertyOptional({ type: [String], example: ['execution.completed', 'market.resolved'] })
  @IsOptional()
  @IsArray()
  @IsString({ each: true })
  events?: string[];

  @ApiPropertyOptional({ description: 'HMAC secret (generated if omitted)' })
  @IsOptional()
  @IsString()
  @MinLength(8)
  secret?: string;
}

export class EmitDto {
  @ApiProperty({ example: 'execution.completed' })
  @IsString()
  eventType: string;

  @ApiProperty({ type: Object })
  @IsObject()
  payload: Record<string, unknown>;
}
