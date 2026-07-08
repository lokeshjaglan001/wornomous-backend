import { BadRequestException } from '@nestjs/common';
import { RiskService } from './risk.service';

const PID = '0x' + 'aa'.repeat(32);

function prismaMock(profile: any = null) {
  return {
    riskProfile: {
      findUnique: jest.fn().mockResolvedValue(profile),
      upsert: jest.fn((a: any) => Promise.resolve({ organizationId: 'org1', ...a.create, ...a.update })),
    },
    riskAlert: { create: jest.fn().mockResolvedValue({}), findMany: jest.fn().mockResolvedValue([]) },
  } as any;
}

function chainMock(liquidatable = false) {
  return {
    read: jest.fn(() => ({
      read: {
        LENDING: jest.fn().mockResolvedValue('0x' + '11'.repeat(32)),
        PERP: jest.fn().mockResolvedValue('0x' + '22'.repeat(32)),
        VAULT: jest.fn().mockResolvedValue('0x' + '33'.repeat(32)),
        checkLiquidatable: jest.fn().mockResolvedValue(liquidatable),
      },
    })),
  } as any;
}

function routingMock(candidates: any[]) {
  return { candidates: jest.fn().mockResolvedValue(candidates) } as any;
}

describe('RiskService', () => {
  describe('getProfile', () => {
    it('returns defaults when none is set', async () => {
      const svc = new RiskService(prismaMock(null), chainMock(), routingMock([]));
      expect(await svc.getProfile('org1')).toMatchObject({ maxConcentrationBps: 5000, maxProtocolRiskScore: 50 });
    });
  });

  describe('assessConcentration', () => {
    it('reports zero for an empty portfolio', async () => {
      const svc = new RiskService(prismaMock(), chainMock(), routingMock([]));
      const r = await svc.assessConcentration('org1', []);
      expect(r).toMatchObject({ totalValue: '0', maxWeightBps: 0, breach: false });
    });

    it('does not breach an evenly split portfolio', async () => {
      const svc = new RiskService(prismaMock(), chainMock(), routingMock([]));
      const r = await svc.assessConcentration('org1', [
        { asset: 'A', value: '5000' },
        { asset: 'B', value: '5000' },
      ]);
      expect(r.maxWeightBps).toBe(5000);
      expect(r.hhiBps).toBe(5000);
      expect(r.breach).toBe(false);
    });

    it('breaches and alerts on a concentrated portfolio', async () => {
      const prisma = prismaMock();
      const svc = new RiskService(prisma, chainMock(), routingMock([]));
      const r = await svc.assessConcentration('org1', [
        { asset: 'A', value: '9000' },
        { asset: 'B', value: '1000' },
      ]);
      expect(r.maxWeightBps).toBe(9000);
      expect(r.breach).toBe(true);
      expect(prisma.riskAlert.create).toHaveBeenCalledWith(
        expect.objectContaining({ data: expect.objectContaining({ type: 'CONCENTRATION' }) }),
      );
    });
  });

  describe('assessProtocols', () => {
    it('flags protocols over the risk threshold and alerts', async () => {
      const prisma = prismaMock();
      const routing = routingMock([{ protocolId: PID, riskScore: 90n }]);
      const svc = new RiskService(prisma, chainMock(), routing);
      const r = await svc.assessProtocols('org1');
      expect(r.breaches).toHaveLength(1);
      expect(prisma.riskAlert.create).toHaveBeenCalledWith(
        expect.objectContaining({ data: expect.objectContaining({ type: 'PROTOCOL' }) }),
      );
    });

    it('passes protocols under the threshold', async () => {
      const svc = new RiskService(prismaMock(), chainMock(), routingMock([{ protocolId: PID, riskScore: 10n }]));
      const r = await svc.assessProtocols('org1');
      expect(r.breaches).toHaveLength(0);
    });
  });

  describe('checkPositionLiquidatable', () => {
    it('rejects an unknown position type', async () => {
      const svc = new RiskService(prismaMock(), chainMock(), routingMock([]));
      await expect(svc.checkPositionLiquidatable('org1', 'BOGUS', '0x01')).rejects.toBeInstanceOf(
        BadRequestException,
      );
    });

    it('resolves the keeper type constant and returns liquidatable, alerting when true', async () => {
      const prisma = prismaMock();
      const svc = new RiskService(prisma, chainMock(true), routingMock([]));
      const r = await svc.checkPositionLiquidatable('org1', 'perp', '0xabc');
      expect(r).toEqual({ positionId: '0xabc', positionType: 'PERP', liquidatable: true });
      expect(prisma.riskAlert.create).toHaveBeenCalledWith(
        expect.objectContaining({ data: expect.objectContaining({ type: 'LIQUIDATION' }) }),
      );
    });

    it('does not alert when a position is healthy', async () => {
      const prisma = prismaMock();
      const svc = new RiskService(prisma, chainMock(false), routingMock([]));
      const r = await svc.checkPositionLiquidatable('org1', 'LENDING', '0xabc');
      expect(r.liquidatable).toBe(false);
      expect(prisma.riskAlert.create).not.toHaveBeenCalled();
    });
  });

  it('getProfile returns the stored row when present', async () => {
    const svc = new RiskService(
      prismaMock({ organizationId: 'org1', maxConcentrationBps: 2000, maxProtocolRiskScore: 10 }),
      chainMock(),
      routingMock([]),
    );
    expect(await svc.getProfile('org1')).toMatchObject({ maxConcentrationBps: 2000 });
  });

  it('setProfile upserts both fields', async () => {
    const prisma = prismaMock();
    const svc = new RiskService(prisma, chainMock(), routingMock([]));
    await svc.setProfile('org1', { maxConcentrationBps: 3000, maxProtocolRiskScore: 20 });
    const call = prisma.riskProfile.upsert.mock.calls[0][0];
    expect(call.update).toEqual({ maxConcentrationBps: 3000, maxProtocolRiskScore: 20 });
  });

  it('lists alerts capped at 200', async () => {
    const prisma = prismaMock();
    const svc = new RiskService(prisma, chainMock(), routingMock([]));
    await svc.listAlerts('org1', 1000);
    expect(prisma.riskAlert.findMany.mock.calls[0][0].take).toBe(200);
  });
});
