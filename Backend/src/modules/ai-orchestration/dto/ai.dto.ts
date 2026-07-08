import { ApiProperty } from '@nestjs/swagger';
import { IsString, MinLength } from 'class-validator';

export class CreateStrategyDto {
  @ApiProperty({
    example: 'Swap 1000 of 0xTokenIn... to 0xTokenOut..., conservative, hold long term',
    description: 'Natural-language investment or swap intent',
  })
  @IsString()
  @MinLength(3)
  intent: string;
}
