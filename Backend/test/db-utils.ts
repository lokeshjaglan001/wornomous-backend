import { PrismaClient } from '@prisma/client';

/** Wipe all Auth tables between tests for isolation. */
export async function truncateAuth(prisma: PrismaClient) {
  await prisma.$executeRawUnsafe(
    'TRUNCATE TABLE "SessionKey","ApiKey","Membership","Organization","Developer" RESTART IDENTITY CASCADE',
  );
}

export async function truncateIndexing(prisma: PrismaClient) {
  await prisma.$executeRawUnsafe('TRUNCATE TABLE "IndexedEvent","IndexCursor" RESTART IDENTITY CASCADE');
}
