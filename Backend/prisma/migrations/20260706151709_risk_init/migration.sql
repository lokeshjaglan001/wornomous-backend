-- CreateTable
CREATE TABLE "RiskProfile" (
    "organizationId" TEXT NOT NULL,
    "maxConcentrationBps" INTEGER NOT NULL DEFAULT 5000,
    "maxProtocolRiskScore" INTEGER NOT NULL DEFAULT 50,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "RiskProfile_pkey" PRIMARY KEY ("organizationId")
);

-- CreateTable
CREATE TABLE "RiskAlert" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "type" TEXT NOT NULL,
    "subject" TEXT NOT NULL,
    "detail" JSONB NOT NULL,
    "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CONSTRAINT "RiskAlert_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "RiskAlert_organizationId_createdAt_idx" ON "RiskAlert"("organizationId", "createdAt");
