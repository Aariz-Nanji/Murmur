CREATE TYPE "public"."folder_tint" AS ENUM('sage', 'tan', 'clay', 'slate', 'moss', 'rose');--> statement-breakpoint
ALTER TABLE "folders" ADD COLUMN "tint" "folder_tint";