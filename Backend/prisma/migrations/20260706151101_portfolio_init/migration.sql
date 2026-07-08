-- CreateEnum
CREATE TYPE "AssetKind" AS ENUM ('TOKEN', 'VAULT');

-- CreateTable
CREATE TABLE "TrackedAsset" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "chainId" INTEGER NOT NULL,
    "address" TEXT NOT NULL,
    "symbol" TEXT,
    "kind" "AssetKind" NOT NULL DEFAULT 'TOKEN',
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "TrackedAsset_pkey" PRIMARY KEY ("id")
);

-- CreateTable
CREATE TABLE "PortfolioSnapshot" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "wallet" TEXT NOT NULL,
    "chainId" INTEGER NOT NULL,
    "holdings" JSONB NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "PortfolioSnapshot_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "TrackedAsset_organizationId_idx" ON "TrackedAsset"("organizationId");

-- CreateIndex
CREATE UNIQUE INDEX "TrackedAsset_organizationId_chainId_address_key" ON "TrackedAsset"("organizationId", "chainId", "address");

-- CreateIndex
CREATE INDEX "PortfolioSnapshot_organizationId_wallet_idx" ON "PortfolioSnapshot"("organizationId", "wallet");
