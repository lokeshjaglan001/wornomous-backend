-- CreateTable
CREATE TABLE "UsageCounter" (
    "id" TEXT NOT NULL,
    "organizationId" TEXT NOT NULL,
    "period" TEXT NOT NULL,
    "category" TEXT NOT NULL,
    "count" INTEGER NOT NULL DEFAULT 0,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "UsageCounter_pkey" PRIMARY KEY ("id")
);

-- CreateIndex
CREATE INDEX "UsageCounter_organizationId_period_idx" ON "UsageCounter"("organizationId", "period");

-- CreateIndex
CREATE UNIQUE INDEX "UsageCounter_organizationId_period_category_key" ON "UsageCounter"("organizationId", "period", "category");
