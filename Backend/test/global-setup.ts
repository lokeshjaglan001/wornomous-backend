// Runs once before the integration/e2e suite: applies migrations to the isolated test database.
import { config } from 'dotenv';
import { execSync } from 'child_process';

export default async function globalSetup() {
  config();
  const url = process.env.DATABASE_URL_TEST;
  if (!url) throw new Error('DATABASE_URL_TEST not set — cannot run integration/e2e tests');
  execSync('npx prisma migrate deploy', {
    env: { ...process.env, DATABASE_URL: url },
    stdio: 'inherit',
  });
}
