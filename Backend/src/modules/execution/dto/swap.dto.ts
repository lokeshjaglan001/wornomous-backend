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

export class SwapDto {
  @ApiProperty()
  @IsEthereumAddress()
  tokenIn: `0x${string}`;

  @ApiProperty()
  @IsEthereumAddress()
  tokenOut: `0x${string}`;

  @ApiProperty({ example: '1000000000000000000' })
  @IsNumberString()
  amountIn: string;

  @ApiPropertyOptional({ example: '0' })
  @IsOptional()
  @IsNumberString()
  minAmountOut?: string;

  @ApiPropertyOptional({ description: 'bytes32 protocolId to pin a protocol' })
  @IsOptional()
  @IsString()
  protocolId?: string;

  @ApiPropertyOptional({ default: 300 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  deadlineSeconds?: number;
}
