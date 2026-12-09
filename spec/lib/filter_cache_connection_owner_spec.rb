# frozen_string_literal: true

require 'rails_helper'

RSpec.describe FilterCache do
  describe '.for_account' do
    let(:cache) { ActiveSupport::Cache::MemoryStore.new }
    let(:source) { Qsql.source }
    let(:account) { Fabricate(:account) }

    before do
      allow(Rails).to receive(:cache).and_return(cache)
    end

    it 'uses the application connection owner on a cache miss, but not on a hit' do
      account_id = account.id
      allow(source).to receive(:with).and_call_original

      2.times { described_class.for_account(account_id) }

      expect(source).to have_received(:with).with(connection_owner: ApplicationRecord).once
    end

    it 'does not retry another connection or fill the cache on a load failure' do
      account_id = account.id
      allow(source).to receive(:with).and_raise(PG::InsufficientPrivilege)

      expect { described_class.for_account(account_id) }.to raise_error(PG::InsufficientPrivilege)
      expect(source).to have_received(:with).once
      expect(cache).to_not exist("filters:v3:#{account_id}")
    end
  end
end
