import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import {
  IsEthereumAddress,
  IsInt,
  IsNumberString,
  IsOptional,
  IsString,
  Min,
} from 'class-validator';

export class CreateMarketDto {
  @ApiPropertyOptional({ description: 'bytes32 market id (generated if omitted)' })
  @IsOptional()
  @IsString()
  marketId?: string;

  @ApiPropertyOptional({ description: 'Human-readable market question', example: 'Will ETH close above $4000 on Dec 31?' })
  @IsOptional()
  @IsString()
  question?: string;

  @ApiPropertyOptional({ description: 'Longer market description / resolution criteria' })
  @IsOptional()
  @IsString()
  description?: string;

  @ApiProperty({ minimum: 2, example: 2 })
  @Type(() => Number)
  @IsInt()
  @Min(2)
  numOutcomes: number;

  @ApiProperty({ example: '1000000000000000000', description: 'LMSR liquidity param b (1e18)' })
  @IsNumberString()
  liquidityParam: string;

  @ApiPropertyOptional({ description: 'Seconds from now the funding window opens (LPs deposit). 0 = now', example: 0, default: 0 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(0)
  fundingDelaySec?: number;

  @ApiPropertyOptional({ description: 'Seconds from now trading opens. 0 = open immediately (no funding phase)', example: 0, default: 0 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(0)
  openDelaySec?: number;

  @ApiProperty({ description: 'Seconds from now trading closes (market closing time)', example: 3600 })
  @Type(() => Number)
  @IsInt()
  @Min(1)
  tradingDeadlineSec: number;

  @ApiPropertyOptional({ description: 'Seconds from now the market resolves (keeper auto-resolves). Defaults to tradingDeadlineSec', example: 3600 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  resolveDelaySec?: number;

  @ApiProperty({ example: 7200, description: 'Dispute window length (seconds)' })
  @Type(() => Number)
  @IsInt()
  @Min(1)
  resolutionTimeoutSec: number;

  @ApiProperty()
  @IsEthereumAddress()
  collateralToken: `0x${string}`;

  @ApiPropertyOptional({ description: 'IOracleProvider address for resolution' })
  @IsOptional()
  @IsEthereumAddress()
  oracleProvider?: `0x${string}`;
}

export class AddLiquidityDto {
  @ApiProperty({ example: '100000000000000000000', description: 'Collateral amount to add (funding phase only)' })
  @IsNumberString()
  amount: string;
}

export class BuyDto {
  @ApiProperty({ minimum: 0 })
  @Type(() => Number)
  @IsInt()
  @Min(0)
  outcome: number;

  @ApiProperty({ example: '1000000000000000000', description: 'share quantity' })
  @IsNumberString()
  amount: string;
}

export class ResolveDto {
  @ApiProperty({ minimum: 0 })
  @Type(() => Number)
  @IsInt()
  @Min(0)
  winningOutcome: number;
}
