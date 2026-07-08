-- CreateEnum
CREATE TYPE "StrategyStatus" AS ENUM ('APPROVED', 'REJECTED', 'EXECUTED');

-- CreateTable
CREATE TABLE "AiStrategy" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "intentText" TEXT NOT NULL,
    "action" TEXT NOT NULL,
    "amount" TEXT NOT NULL,
    "riskTolerance" TEXT NOT NULL,
    "timeHorizon" TEXT NOT NULL,
    "allocations" JSONB NOT NULL,
    "rationale" TEXT NOT NULL,
    "status" "StrategyStatus" NOT NULL DEFAULT 'APPROVED',
    "reason" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "AiStrategy_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "AiStrategy_organizationId_idx" ON "AiStrategy"("organizationId");
