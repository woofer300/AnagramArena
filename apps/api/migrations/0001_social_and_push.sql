CREATE TABLE `blocks` (
	`owner` text NOT NULL,
	`target` text NOT NULL,
	PRIMARY KEY(`owner`, `target`),
	FOREIGN KEY (`owner`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`target`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `blocked` ON `blocks` (`target`);--> statement-breakpoint
CREATE TABLE `devices` (
	`token` text PRIMARY KEY NOT NULL,
	`owner` text NOT NULL,
	`session` text NOT NULL,
	FOREIGN KEY (`owner`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`session`) REFERENCES `sessions`(`digest`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `device_owner` ON `devices` (`owner`);--> statement-breakpoint
CREATE TABLE `friendships` (
	`pair` text PRIMARY KEY NOT NULL,
	`sender` text NOT NULL,
	`target` text NOT NULL,
	`accepted` integer DEFAULT false NOT NULL,
	FOREIGN KEY (`sender`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`target`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `sent` ON `friendships` (`sender`);--> statement-breakpoint
CREATE INDEX `received` ON `friendships` (`target`);--> statement-breakpoint
CREATE TABLE `friend_links` (
	`owner` text PRIMARY KEY NOT NULL,
	`token` text NOT NULL,
	FOREIGN KEY (`owner`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE UNIQUE INDEX `friend_links_token_unique` ON `friend_links` (`token`);--> statement-breakpoint
CREATE TABLE `notification_outbox` (
	`id` text NOT NULL,
	`token` text NOT NULL,
	`owner` text NOT NULL,
	`actor` text NOT NULL,
	`kind` text NOT NULL,
	`matchID` text,
	`attempts` integer DEFAULT 0 NOT NULL,
	`retryAt` integer DEFAULT 0 NOT NULL,
	PRIMARY KEY(`id`, `token`),
	FOREIGN KEY (`token`) REFERENCES `devices`(`token`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`owner`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade,
	FOREIGN KEY (`actor`) REFERENCES `users`(`id`) ON UPDATE no action ON DELETE cascade
);
--> statement-breakpoint
CREATE INDEX `due_pushes` ON `notification_outbox` (`retryAt`);