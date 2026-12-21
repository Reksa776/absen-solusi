ALTER TABLE `workspace_members`
  ADD COLUMN `leader_member_id` CHAR(36) NULL;

CREATE INDEX `workspace_members_tenant_id_leader_member_id_idx`
  ON `workspace_members`(`tenant_id`, `leader_member_id`);

ALTER TABLE `workspace_members`
  ADD CONSTRAINT `workspace_members_leader_member_id_fkey`
  FOREIGN KEY (`leader_member_id`) REFERENCES `workspace_members`(`id`)
  ON DELETE SET NULL ON UPDATE CASCADE;
