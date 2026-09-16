CREATE TYPE "public"."note_job_profile" AS ENUM('automatic', 'premium');--> statement-breakpoint
ALTER TABLE "note_jobs" ADD COLUMN "profile" "note_job_profile" DEFAULT 'automatic' NOT NULL;