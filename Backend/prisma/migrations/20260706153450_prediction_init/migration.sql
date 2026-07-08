-- CreateEnum
CREATE TYPE "MarketStatus" AS ENUM ('OPEN', 'PENDING', 'RESOLVED', 'DISPUTED');

-- CreateTable
CREATE TABLE "PredictionMarket" (
    "marketId" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "numOutcomes" INTEGER NOT NULL,
    "liquidityParam" TEXT NOT NULL,
    "collateralToken" TEXT NOT NULL,
    "pricingModule" TEXT NOT NULL,
    "oracleProvider" TEXT,
    "status" "MarketStatus" NOT NULL DEFAULT 'OPEN',
    "winningOutcome" INTEGER,
    "txHash" TEXT,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "PredictionMarket_pkey" PRIMARY KEY ("marketId")
);

-- CreateTable
CREATE TABLE "MarketTrade" (
    "id" TEXT NOT NULL,
    "marketId" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "outcome" INTEGER NOT NULL,
    "amount" TEXT NOT NULL,
    "isBuy" BOOLEAN NOT NULL,
    "txHash" TEXT NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "MarketTrade_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "PredictionMarket_organizationId_idx" ON "PredictionMarket"("organizationId");

-- CreateIndex
CREATE INDEX "MarketTrade_marketId_idx" ON "MarketTrade"("marketId");

-- AddForeignKey
ALTER TABLE "MarketTrade" ADD CONSTRAINT "MarketTrade_marketId_fkey" FOREIGN KEY ("marketId") REFERENCES "PredictionMarket"("marketId") ON DELETE CASCADE ON UPDATE CASCADE;
