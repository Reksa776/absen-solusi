CREATE TABLE `member_leader_assignments` (
  `tenant_id` CHAR(36) NOT NULL,
  `member_id` CHAR(36) NOT NULL,
  `leader_member_id` CHAR(36) NOT NULL,
  `created_at` DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),

  PRIMARY KEY (`tenant_id`, `member_id`, `leader_member_id`),
  INDEX `member_leader_assignments_tenant_id_leader_member_id_idx` (`tenant_id`, `leader_member_id`),
  CONSTRAINT `member_leader_assignments_member_fkey`
    FOREIGN KEY (`tenant_id`, `member_id`) REFERENCES `workspace_members` (`tenant_id`, `id`)
    ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT `member_leader_assignments_leader_fkey`
    FOREIGN KEY (`tenant_id`, `leader_member_id`) REFERENCES `workspace_members` (`tenant_id`, `id`)
    ON DELETE CASCADE ON UPDATE CASCADE
) DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

INSERT INTO `member_leader_assignments` (`tenant_id`, `member_id`, `leader_member_id`)
SELECT `tenant_id`, `id`, `leader_member_id`
FROM `workspace_members`
WHERE `leader_member_id` IS NOT NULL;

ALTER TABLE `workspace_members`
  DROP FOREIGN KEY `workspace_members_leader_member_id_fkey`,
  DROP INDEX `workspace_members_tenant_id_leader_member_id_idx`,
  DROP COLUMN `leader_member_id`;
