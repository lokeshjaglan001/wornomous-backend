import { ApiPropertyOptional } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsInt, IsOptional, IsString, Max, Min } from 'class-validator';

export class QueryEventsDto {
  @ApiPropertyOptional({ example: 'RouterContract' })
  @IsOptional()
  @IsString()
  contractName?: string;

  @ApiPropertyOptional({ example: 'ExecutionCompleted' })
  @IsOptional()
  @IsString()
  eventName?: string;

  @ApiPropertyOptional({ example: '0x5FC8d32690cc91D4c39d9d3abcBD16989F875707' })
  @IsOptional()
  @IsString()
  address?: string;

  @ApiPropertyOptional({ default: 50, maximum: 500 })
  @IsOptional()
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(500)
  limit?: number;
}
