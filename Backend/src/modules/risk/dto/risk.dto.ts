import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import {
  IsArray,
  IsInt,
  IsNumberString,
  IsOptional,
  IsString,
  Max,
  Min,
  ValidateNested,
} from 'class-validator';

export class RiskProfileDto {
  @ApiPropertyOptional({ minimum: 1, maximum: 10000 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(10000)
  maxConcentrationBps?: number;

  @ApiPropertyOptional({ minimum: 0 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(0)
  maxProtocolRiskScore?: number;
}

export class HoldingValueDto {
  @ApiProperty()
  @IsString()
  asset: string;

  @ApiProperty({ description: 'comparable value in base units (e.g. USD)' })
  @IsNumberString()
  value: string;
}

export class ConcentrationDto {
  @ApiProperty({ type: [HoldingValueDto] })
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => HoldingValueDto)
  holdings: HoldingValueDto[];
}
