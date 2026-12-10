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
end
