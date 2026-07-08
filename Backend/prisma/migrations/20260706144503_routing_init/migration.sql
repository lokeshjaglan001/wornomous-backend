-- CreateTable
CREATE TABLE "ProtocolStats" (
    "protocolId" TEXT NOT NULL,
    "chainId" INTEGER NOT NULL,
    "successCount" INTEGER NOT NULL DEFAULT 0,
    "failureCount" INTEGER NOT NULL DEFAULT 0,
    "updatedAt" TIMESTAMP(3) NOT NULL,

    CONSTRAINT "ProtocolStats_pkey" PRIMARY KEY ("protocolId")
);
