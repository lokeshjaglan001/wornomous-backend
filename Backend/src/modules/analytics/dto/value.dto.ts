import { ApiProperty } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsArray, IsNumberString, IsString, ValidateNested } from 'class-validator';

export class HoldingAmountDto {
  @ApiProperty()
  @IsString()
  asset: string;

  @ApiProperty({ description: 'token amount in base units' })
  @IsNumberString()
  amount: string;
}

export class ValueDto {
  @ApiProperty({ type: [HoldingAmountDto] })
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => HoldingAmountDto)
  holdings: HoldingAmountDto[];
}
