# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Quotes::BlockReads, :clean_committed_records, use_transactional_tests: false do
  let!(:actor) { Fabricate(:account) }
  let!(:target) { Fabricate(:account) }

  it 'reads exactly the requested pair and observes a later committed block', :aggregate_failures do
    allow(Relationships::Blocks::Queries::ExistsPair).to receive(:call).and_call_original

    expect(described_class.blocking?(actor, target)).to be(false)
    on_separate_database_connection(Block) { Block.create!(account: actor, target_account: target) }

    expect(described_class.blocking?(actor, target)).to be(true)
    expect(described_class.blocking?(target, actor)).to be(false)
    expect(Relationships::Blocks::Queries::ExistsPair).to have_received(:call).with(anything, account_id: actor.id, target_account_id: target.id).twice
    expect(Relationships::Blocks::Queries::ExistsPair).to have_received(:call).with(anything, account_id: target.id, target_account_id: actor.id).once
  end

  it 'honors an explicit relationship snapshot without sharing it with another account instance', :aggregate_failures do
    actor.preload_relations!([target.id], [target.domain])
    on_separate_database_connection(Block) { Block.create!(account: actor, target_account: target) }
    allow(Relationships::Blocks::Queries::ExistsPair).to receive(:call).and_call_original

    expect(actor.blocking?(target, source: described_class)).to be(false)
    expect(Relationships::Blocks::Queries::ExistsPair).not_to have_received(:call)
    expect(Account.find(actor.id).blocking?(target, source: described_class)).to be(true)
    expect(Relationships::Blocks::Queries::ExistsPair).to have_received(:call).with(anything, account_id: actor.id, target_account_id: target.id).once
  end
end
