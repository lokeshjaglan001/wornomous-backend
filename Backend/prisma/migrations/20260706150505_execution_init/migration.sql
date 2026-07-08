-- CreateEnum
CREATE TYPE "ExecutionStatus" AS ENUM ('PENDING', 'CONFIRMED', 'FAILED');

-- CreateTable
CREATE TABLE "Execution" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "protocolId" TEXT NOT NULL,
    "tokenIn" TEXT NOT NULL,
    "tokenOut" TEXT NOT NULL,
    "amountIn" TEXT NOT NULL,
    "minAmountOut" TEXT NOT NULL,
    "estimatedOut" TEXT,
    "status" "ExecutionStatus" NOT NULL DEFAULT 'PENDING',
    "txHash" TEXT,
    "amountOut" TEXT,
    "failureReason" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "Execution_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "Execution_organizationId_idx" ON "Execution"("organizationId");

-- CreateIndex
CREATE INDEX "Execution_status_idx" ON "Execution"("status");
