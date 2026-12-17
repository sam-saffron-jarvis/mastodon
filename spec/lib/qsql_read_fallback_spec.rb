# frozen_string_literal: true

require 'rails_helper'

RSpec.describe QsqlReadFallback do
  describe '.eligible_error?' do
    it 'recognizes a prepared read failure through either qsql Rails error representation' do
      cause = PG::InvalidSqlStatementName.new

      expect(described_class.eligible_error?(cause)).to be(true)
      expect do
        raise ActiveRecord::StatementInvalid.new, cause: cause
      end.to raise_error(ActiveRecord::StatementInvalid) { |error| expect(described_class.eligible_error?(error)).to be(true) }
    end

    it 'does not treat a uniqueness conflict or an unrelated Rails error as a fallback' do
      expect(described_class.eligible_error?(ActiveRecord::StatementInvalid.new)).to be(false)
      expect do
        raise ActiveRecord::RecordNotUnique.new, cause: PG::UniqueViolation.new
      end.to raise_error(ActiveRecord::RecordNotUnique) { |error| expect(described_class.eligible_error?(error)).to be(false) }
    end
  end

  describe '.recoverable?' do
    let(:pg) { instance_double(PG::Connection, finished?: false, status: PG::CONNECTION_OK, transaction_status: PG::PQTRANS_IDLE, pipeline_status: PG::PQ_PIPELINE_OFF) }
    let(:db) { instance_double(Qsql::DB, pg:) }

    it 'allows a translated read cancellation on an idle connection' do
      error = begin
        raise ActiveRecord::QueryCanceled, cause: PG::QueryCanceled.new
      rescue ActiveRecord::QueryCanceled => e
        e
      end

      expect(described_class.recoverable?(error, db)).to be(true)
    end

    it 'does not allow even eligible errors on a failed transaction or active pipeline', :aggregate_failures do
      error = PG::InvalidSqlStatementName.new
      allow(pg).to receive(:transaction_status).and_return(PG::PQTRANS_INERROR)
      expect(described_class.recoverable?(error, db)).to be(false)

      allow(pg).to receive(:transaction_status).and_return(PG::PQTRANS_IDLE)
      allow(pg).to receive(:pipeline_status).and_return(PG::PQ_PIPELINE_ON)
      expect(described_class.recoverable?(error, db)).to be(false)
    end

    it 'does not allow an eligible error on a finished connection' do
      allow(pg).to receive(:finished?).and_return(true)

      expect(described_class.recoverable?(PG::DuplicatePstatement.new, db)).to be(false)
    end
  end
end
