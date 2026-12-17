# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Vacuum::BackupsVacuum do
  subject { described_class.new(retention_period) }

  let(:retention_period) { 7.days }

  describe '#perform' do
    let!(:expired_backup) { Fabricate(:backup, created_at: (retention_period + 1.day).ago) }
    let!(:other_expired_backup) { Fabricate(:backup, created_at: (retention_period + 2.days).ago) }
    let!(:current_backup) { Fabricate(:backup) }

    it 'deletes backups past the retention period across batches but preserves recent backups' do
      stub_const('Backup::BATCH_SIZE', 1)

      subject.perform

      expect { expired_backup.reload }
        .to raise_error ActiveRecord::RecordNotFound
      expect { other_expired_backup.reload }
        .to raise_error ActiveRecord::RecordNotFound
      expect { current_backup.reload }
        .to_not raise_error
    end
  end
end
