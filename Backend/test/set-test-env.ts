// Runs in each worker before the test file imports. Repoints the DB to the isolated test database
// so the app (Prisma) never touches the dev DB. @nestjs/config's dotenv load will not override an
// already-set process.env var, so this wins.
import { config } from 'dotenv';

config();
process.env.NODE_ENV = 'test';
if (process.env.DATABASE_URL_TEST) {
  process.env.DATABASE_URL = process.env.DATABASE_URL_TEST;
}
