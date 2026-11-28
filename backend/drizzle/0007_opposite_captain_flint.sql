-- Drive export: users, devices.user_id, and the export tables.
--
-- HAND-EDITED after `pnpm db:generate`, in one place only: the `devices.user_id` block below.
-- The generator emits `ADD COLUMN "user_id" uuid DEFAULT murmur_default_user_id() NOT NULL` in a
-- single statement, which fails twice over on a real database: the function does not exist (the
-- generator does not create functions), and every existing device would need a user before the
-- column could be NOT NULL. So the block instead creates the function, inserts the one default
-- user, adds the column nullable, backfills every existing device onto that user, and only then
-- sets NOT NULL and the default. The rest of the file is exactly as generated.
--
-- `murmur_default_user_id()` exists because Postgres does not allow a subquery in a DEFAULT, and a
-- device inserted without a user must still join the default one. See `devices.userId` in
-- `src/db/schema.ts`.
CREATE TYPE "public"."drive_folder_origin" AS ENUM('picked', 'created');--> statement-breakpoint
CREATE TYPE "public"."export_item_status" AS ENUM('pending', 'running', 'done', 'skipped', 'failed');--> statement-breakpoint
CREATE TYPE "public"."export_kind" AS ENUM('bulk', 'single');--> statement-breakpoint
CREATE TYPE "public"."export_mode" AS ENUM('mirror', 'map', 'single');--> statement-breakpoint
CREATE TYPE "public"."export_run_status" AS ENUM('pending', 'preparing', 'running', 'finished', 'paused_reconnect', 'failed', 'cancelled');--> statement-breakpoint
CREATE TYPE "public"."google_connection_status" AS ENUM('active', 'needs_reconnect');--> statement-breakpoint
CREATE TYPE "public"."oauth_purpose" AS ENUM('connect', 'pick');--> statement-breakpoint
CREATE TABLE "capture_exports" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"google_account_id" text NOT NULL,
	"capture_id" uuid NOT NULL,
	"parent_drive_folder_id" text NOT NULL,
	"drive_file_id" text NOT NULL,
	"note_id" uuid,
	"content_hash" text NOT NULL,
	"exported_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "drive_folders" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"connection_id" uuid NOT NULL,
	"drive_folder_id" text NOT NULL,
	"name" text NOT NULL,
	"origin" "drive_folder_origin" NOT NULL,
	"murmur_folder_id" uuid,
	"parent_drive_folder_id" text,
	"request_id" uuid,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "export_items" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"run_id" uuid NOT NULL,
	"user_id" uuid NOT NULL,
	"capture_id" uuid NOT NULL,
	"parent_drive_folder_id" text,
	"status" "export_item_status" DEFAULT 'pending' NOT NULL,
	"outcome" text,
	"attempts" integer DEFAULT 0 NOT NULL,
	"next_attempt_at" timestamp with time zone DEFAULT now() NOT NULL,
	"error_code" text,
	"last_error" text,
	"drive_file_id" text,
	"version" integer DEFAULT 0 NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "export_runs" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"connection_id" uuid,
	"google_account_id" text NOT NULL,
	"kind" "export_kind" NOT NULL,
	"mode" "export_mode" NOT NULL,
	"status" "export_run_status" DEFAULT 'pending' NOT NULL,
	"request" jsonb NOT NULL,
	"plan" jsonb,
	"error_code" text,
	"last_error" text,
	"version" integer DEFAULT 0 NOT NULL,
	"created_by_device_id" uuid,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	"finished_at" timestamp with time zone
);
--> statement-breakpoint
CREATE TABLE "folder_mappings" (
	"user_id" uuid NOT NULL,
	"connection_id" uuid NOT NULL,
	"folder_id" uuid NOT NULL,
	"drive_folder_ref" uuid NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL,
	CONSTRAINT "folder_mappings_connection_id_folder_id_pk" PRIMARY KEY("connection_id","folder_id")
);
--> statement-breakpoint
CREATE TABLE "google_connections" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"google_account_id" text NOT NULL,
	"google_email" text NOT NULL,
	"refresh_token_enc" text NOT NULL,
	"scopes" text NOT NULL,
	"status" "google_connection_status" DEFAULT 'active' NOT NULL,
	"default_drive_folder_id" text,
	"last_error" text,
	"connected_at" timestamp with time zone DEFAULT now() NOT NULL,
	"updated_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "oauth_sessions" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"user_id" uuid NOT NULL,
	"device_id" uuid NOT NULL,
	"state_hash" text NOT NULL,
	"code_verifier" text NOT NULL,
	"purpose" "oauth_purpose" NOT NULL,
	"target" jsonb NOT NULL,
	"expires_at" timestamp with time zone NOT NULL,
	"consumed_at" timestamp with time zone,
	"result" jsonb,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
CREATE TABLE "users" (
	"id" uuid PRIMARY KEY DEFAULT gen_random_uuid() NOT NULL,
	"name" text NOT NULL,
	"is_default" boolean DEFAULT false NOT NULL,
	"created_at" timestamp with time zone DEFAULT now() NOT NULL
);
--> statement-breakpoint
-- HAND-EDITED (see the note at the top of this file). Generated as one line:
--   ALTER TABLE "devices" ADD COLUMN "user_id" uuid DEFAULT murmur_default_user_id() NOT NULL;
CREATE FUNCTION "public"."murmur_default_user_id"() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT "id" FROM "public"."users" WHERE "is_default" $$;--> statement-breakpoint
INSERT INTO "users" ("name", "is_default") VALUES ('Owner', true);--> statement-breakpoint
ALTER TABLE "devices" ADD COLUMN "user_id" uuid;--> statement-breakpoint
UPDATE "devices" SET "user_id" = (SELECT "id" FROM "users" WHERE "is_default");--> statement-breakpoint
ALTER TABLE "devices" ALTER COLUMN "user_id" SET NOT NULL;--> statement-breakpoint
ALTER TABLE "devices" ALTER COLUMN "user_id" SET DEFAULT murmur_default_user_id();--> statement-breakpoint
ALTER TABLE "capture_exports" ADD CONSTRAINT "capture_exports_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "capture_exports" ADD CONSTRAINT "capture_exports_capture_id_captures_id_fk" FOREIGN KEY ("capture_id") REFERENCES "public"."captures"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "capture_exports" ADD CONSTRAINT "capture_exports_note_id_notes_id_fk" FOREIGN KEY ("note_id") REFERENCES "public"."notes"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "drive_folders" ADD CONSTRAINT "drive_folders_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "drive_folders" ADD CONSTRAINT "drive_folders_connection_id_google_connections_id_fk" FOREIGN KEY ("connection_id") REFERENCES "public"."google_connections"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "drive_folders" ADD CONSTRAINT "drive_folders_murmur_folder_id_folders_id_fk" FOREIGN KEY ("murmur_folder_id") REFERENCES "public"."folders"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_items" ADD CONSTRAINT "export_items_run_id_export_runs_id_fk" FOREIGN KEY ("run_id") REFERENCES "public"."export_runs"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_items" ADD CONSTRAINT "export_items_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_items" ADD CONSTRAINT "export_items_capture_id_captures_id_fk" FOREIGN KEY ("capture_id") REFERENCES "public"."captures"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_runs" ADD CONSTRAINT "export_runs_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_runs" ADD CONSTRAINT "export_runs_connection_id_google_connections_id_fk" FOREIGN KEY ("connection_id") REFERENCES "public"."google_connections"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "export_runs" ADD CONSTRAINT "export_runs_created_by_device_id_devices_id_fk" FOREIGN KEY ("created_by_device_id") REFERENCES "public"."devices"("id") ON DELETE set null ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "folder_mappings" ADD CONSTRAINT "folder_mappings_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "folder_mappings" ADD CONSTRAINT "folder_mappings_connection_id_google_connections_id_fk" FOREIGN KEY ("connection_id") REFERENCES "public"."google_connections"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "folder_mappings" ADD CONSTRAINT "folder_mappings_folder_id_folders_id_fk" FOREIGN KEY ("folder_id") REFERENCES "public"."folders"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "folder_mappings" ADD CONSTRAINT "folder_mappings_drive_folder_ref_drive_folders_id_fk" FOREIGN KEY ("drive_folder_ref") REFERENCES "public"."drive_folders"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "google_connections" ADD CONSTRAINT "google_connections_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "oauth_sessions" ADD CONSTRAINT "oauth_sessions_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
ALTER TABLE "oauth_sessions" ADD CONSTRAINT "oauth_sessions_device_id_devices_id_fk" FOREIGN KEY ("device_id") REFERENCES "public"."devices"("id") ON DELETE cascade ON UPDATE no action;--> statement-breakpoint
CREATE UNIQUE INDEX "capture_exports_key_idx" ON "capture_exports" USING btree ("user_id","google_account_id","capture_id","parent_drive_folder_id");--> statement-breakpoint
CREATE INDEX "capture_exports_user_capture_idx" ON "capture_exports" USING btree ("user_id","capture_id");--> statement-breakpoint
CREATE UNIQUE INDEX "drive_folders_connection_drive_id_idx" ON "drive_folders" USING btree ("connection_id","drive_folder_id");--> statement-breakpoint
CREATE UNIQUE INDEX "drive_folders_mirror_idx" ON "drive_folders" USING btree ("connection_id","murmur_folder_id","parent_drive_folder_id") WHERE "drive_folders"."origin" = 'created' and "drive_folders"."murmur_folder_id" is not null;--> statement-breakpoint
CREATE UNIQUE INDEX "drive_folders_request_id_idx" ON "drive_folders" USING btree ("connection_id","request_id") WHERE "drive_folders"."request_id" is not null;--> statement-breakpoint
CREATE INDEX "drive_folders_user_id_idx" ON "drive_folders" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "export_items_run_capture_idx" ON "export_items" USING btree ("run_id","capture_id");--> statement-breakpoint
CREATE INDEX "export_items_status_idx" ON "export_items" USING btree ("status","next_attempt_at");--> statement-breakpoint
CREATE INDEX "export_items_run_status_idx" ON "export_items" USING btree ("run_id","status");--> statement-breakpoint
CREATE UNIQUE INDEX "export_runs_active_bulk_idx" ON "export_runs" USING btree ("user_id") WHERE "export_runs"."kind" = 'bulk' and "export_runs"."status" in ('pending', 'preparing', 'running', 'paused_reconnect');--> statement-breakpoint
CREATE INDEX "export_runs_user_status_idx" ON "export_runs" USING btree ("user_id","status");--> statement-breakpoint
CREATE INDEX "folder_mappings_user_id_idx" ON "folder_mappings" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "google_connections_user_id_idx" ON "google_connections" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "oauth_sessions_state_hash_idx" ON "oauth_sessions" USING btree ("state_hash");--> statement-breakpoint
CREATE INDEX "oauth_sessions_user_id_idx" ON "oauth_sessions" USING btree ("user_id");--> statement-breakpoint
CREATE UNIQUE INDEX "users_is_default_idx" ON "users" USING btree ("is_default") WHERE "users"."is_default";--> statement-breakpoint
ALTER TABLE "devices" ADD CONSTRAINT "devices_user_id_users_id_fk" FOREIGN KEY ("user_id") REFERENCES "public"."users"("id") ON DELETE no action ON UPDATE no action;--> statement-breakpoint
CREATE INDEX "devices_user_id_idx" ON "devices" USING btree ("user_id");