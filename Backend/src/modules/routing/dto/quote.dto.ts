import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { IsEthereumAddress, IsNumberString, IsOptional, IsString } from 'class-validator';

export class QuoteDto {
  @ApiProperty({ example: '0xTokenIn...' })
  @IsEthereumAddress()
  tokenIn: `0x${string}`;

  @ApiProperty({ example: '0xTokenOut...' })
  @IsEthereumAddress()
  tokenOut: `0x${string}`;

  @ApiProperty({ example: '1000000000000000000', description: 'amountIn in base units (uint256)' })
  @IsNumberString()
  amountIn: string;

  @ApiPropertyOptional({ description: 'bytes32 protocolId to pin a single protocol' })
  @IsOptional()
  @IsString()
  protocolId?: string;
}
