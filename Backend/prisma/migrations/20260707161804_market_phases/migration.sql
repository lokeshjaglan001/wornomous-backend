-- AlterEnum
-- This migration adds more than one value to an enum.
-- With PostgreSQL versions 11 and earlier, this is not possible
-- in a single migration. This can be worked around by creating
-- multiple migrations, each migration adding only one value to
-- the enum.


ALTER TYPE "MarketStatus" ADD VALUE 'FUNDING';
ALTER TYPE "MarketStatus" ADD VALUE 'CLOSED';

-- AlterTable
ALTER TABLE "PredictionMarket" ADD COLUMN     "closeTime" TIMESTAMP(3),
ADD COLUMN     "fundingTime" TIMESTAMP(3),
ADD COLUMN     "openTime" TIMESTAMP(3),
ADD COLUMN     "resolveTime" TIMESTAMP(3);
