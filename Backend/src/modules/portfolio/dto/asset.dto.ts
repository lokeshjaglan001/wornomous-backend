import { ApiProperty, ApiPropertyOptional } from '@nestjs/swagger';
import { IsEnum, IsEthereumAddress, IsOptional, IsString } from 'class-validator';
import { AssetKind } from '@prisma/client';

export class AddAssetDto {
  @ApiProperty()
  @IsEthereumAddress()
  address: string;

  @ApiPropertyOptional({ enum: AssetKind, default: AssetKind.TOKEN })
  @IsOptional()
  @IsEnum(AssetKind)
  kind?: AssetKind;

  @ApiPropertyOptional()
  @IsOptional()
  @IsString()
  symbol?: string;
}
