CREATE TYPE "public"."note_job_status" AS ENUM('pending', 'running', 'done', 'failed');--> statement-breakpoint
CREATE TABLE "note_jobs" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"capture_id" uuid NOT NULL,
	"status" "note_job_status" DEFAULT 'pending' NOT NULL,
	"attempts" integer DEFAULT 0 NOT NULL,
	"next_attempt_at" timestamp with time zone DEFAULT now() NOT NULL,
	"chunks_total" integer DEFAULT 0 NOT NULL,
	"chunk_summaries" jsonb DEFAULT '[]'::jsonb NOT NULL,
	"model" text,
	"last_error" text,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
ALTER TABLE "note_jobs" ADD CONSTRAINT "note_jobs_capture_id_captures_id_fk" FOREIGN KEY ("capture_id") REFERENCES "public"."captures"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE UNIQUE INDEX "note_jobs_capture_id_idx" ON "note_jobs" USING btree ("capture_id");--> statement-breakpoint
CREATE INDEX "note_jobs_status_idx" ON "note_jobs" USING btree ("status","next_attempt_at");