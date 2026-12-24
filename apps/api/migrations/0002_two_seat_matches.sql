CREATE TABLE `matches` (
	`revision` integer PRIMARY KEY AUTOINCREMENT NOT NULL,
	`id` text NOT NULL,
	`mode` text NOT NULL,
	`plan` text NOT NULL,
	`host` text NOT NULL,
	`guest` text,
	`joinID` text,
	`accepted` integer DEFAULT false NOT NULL,
	`declined` integer DEFAULT false NOT NULL,
	`hostAttempt` text,
	`guestAttempt` text,
	`liveStart` integer,
	`created` integer NOT NULL,
	`completed` integer,
	`outcome` text
);
--> statement-breakpoint
CREATE UNIQUE INDEX `matches_id_unique` ON `matches` (`id`);--> statement-breakpoint
CREATE UNIQUE INDEX `matches_joinID_unique` ON `matches` (`joinID`);--> statement-breakpoint
CREATE INDEX `host_changes` ON `matches` (`host`,`revision`);--> statement-breakpoint
CREATE INDEX `guest_changes` ON `matches` (`guest`,`revision`);--> statement-breakpoint
CREATE INDEX `open_matches` ON `matches` (`mode`,`guest`,`declined`,`created`);--> statement-breakpoint
CREATE TABLE `results` (
	`matchID` text NOT NULL,
	`owner` text NOT NULL,
	`performance` text NOT NULL,
	`score` integer NOT NULL,
	`forfeited` integer NOT NULL,
	`tape` blob,
	PRIMARY KEY(`matchID`, `owner`),
	FOREIGN KEY (`matchID`) REFERENCES `matches`(`id`) ON UPDATE no action ON DELETE cascade
);
