# frozen_string_literal: true

class Vacuum::BackupsVacuum
  def initialize(retention_period)
    @retention_period = retention_period
  end

  def perform
    vacuum_expired_backups! if retention_period?
  end

  private

  def vacuum_expired_backups!
    Backup.destroy_expired(before: @retention_period.ago)
  end

  def retention_period?
    @retention_period.present?
  end
end
