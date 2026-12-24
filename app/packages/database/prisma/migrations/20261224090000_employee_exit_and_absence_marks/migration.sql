ALTER TABLE `workspace_members`
  ADD COLUMN `inactive_reason` VARCHAR(40) NULL,
  ADD COLUMN `inactive_note` VARCHAR(500) NULL,
  ADD COLUMN `inactive_at` DATETIME(3) NULL;

CREATE TABLE `attendance_absence_marks` (
  `id` CHAR(36) NOT NULL,
  `tenant_id` CHAR(36) NOT NULL,
  `member_id` CHAR(36) NOT NULL,
  `work_date` DATE NOT NULL,
  `reason` VARCHAR(1000) NOT NULL,
  `recorded_by_member_id` CHAR(36) NOT NULL,
  `created_at` DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  UNIQUE INDEX `attendance_absence_marks_tenant_id_member_id_work_date_key` (`tenant_id`, `member_id`, `work_date`),
  INDEX `attendance_absence_marks_tenant_id_work_date_idx` (`tenant_id`, `work_date`),
  PRIMARY KEY (`id`),
  CONSTRAINT `attendance_absence_marks_tenant_id_member_id_fkey` FOREIGN KEY (`tenant_id`, `member_id`) REFERENCES `workspace_members` (`tenant_id`, `id`) ON DELETE CASCADE ON UPDATE CASCADE
) DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
