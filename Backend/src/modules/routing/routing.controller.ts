import { Body, Controller, Get, Post, UseGuards } from '@nestjs/common';
import { ApiOperation, ApiSecurity, ApiTags } from '@nestjs/swagger';
import { ApiKeyGuard } from '../auth/guards/api-key.guard';
import { RoutingService } from './routing.service';
import { QuoteDto } from './dto/quote.dto';

@ApiTags('routing')
@ApiSecurity('api-key')
@UseGuards(ApiKeyGuard)
@Controller('routing')
export class RoutingController {
  constructor(private readonly routing: RoutingService) {}

  @Post('quote')
  @ApiOperation({ summary: 'Compute the best route + ranked alternatives for a swap' })
  quote(@Body() dto: QuoteDto) {
    return this.routing.quote(dto);
  }

  @Get('protocols')
  @ApiOperation({ summary: 'List active protocols scored by reliability + risk' })
  protocols() {
    return this.routing.getProtocols();
  }
}
