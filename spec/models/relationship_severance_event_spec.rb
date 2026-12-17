# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RelationshipSeveranceEvent do
  let(:local_account)  { Fabricate(:account) }
  let(:remote_account) { Fabricate(:account, domain: 'example.com') }
  let(:event)          { Fabricate(:relationship_severance_event) }

  describe '#import_from_active_follows!' do
    before do
      local_account.follow!(remote_account)
      Fabricate(:severed_relationship, local_account: local_account, remote_account: remote_account)
    end

    it 'imports the follow relationships with the expected direction' do
      event.import_from_active_follows!(Follow.each_outgoing(local_account.id))

      relationships = SeveredRelationship.for_event(event.id)
      expect(relationships.size).to eq 1
      expect(relationships[0].account).to eq local_account
      expect(relationships[0].target_account).to eq remote_account
    end
  end

  describe '#import_from_passive_follows!' do
    before do
      remote_account.follow!(local_account)
    end

    it 'imports the follow relationships with the expected direction' do
      event.import_from_passive_follows!(Follow.each_incoming(local_account.id))

      relationships = SeveredRelationship.for_event(event.id)
      expect(relationships.size).to eq 1
      expect(relationships[0].account).to eq remote_account
      expect(relationships[0].target_account).to eq local_account
    end
  end

  describe '#affected_local_accounts' do
    before do
      Fabricate(:severed_relationship, relationship_severance_event: event, local_account: local_account, remote_account: remote_account, direction: :active)
    end

    it 'correctly lists local accounts' do
      expect(event.affected_local_accounts.to_a).to contain_exactly(local_account)
    end
  end

  it 'snapshots follow preferences and ignores repeated imports of the same directed follow' do
    active = local_account.follow!(remote_account, reblogs: false, notify: true, languages: %w(en fr))
    passive = remote_account.follow!(local_account)

    event.import_from_active_follows!([active])
    event.import_from_active_follows!([active])
    event.import_from_passive_follows!([passive])

    expect(SeveredRelationship.for_event(event.id)).to contain_exactly(
      have_attributes(direction: 'active', show_reblogs: false, notify: true, languages: %w(en fr)),
      have_attributes(direction: 'passive', show_reblogs: true, notify: false, languages: nil)
    )
  end

  it 'visits each affected account exactly once when notification pages span multiple directions' do
    stub_const('RelationshipSeveranceEvent::NOTIFICATION_BATCH_SIZE', 1)
    second_account = Fabricate(:account)
    Fabricate(:severed_relationship, relationship_severance_event: event, local_account: local_account, direction: :active)
    Fabricate(:severed_relationship, relationship_severance_event: event, local_account: local_account, direction: :passive)
    Fabricate(:severed_relationship, relationship_severance_event: event, local_account: second_account, direction: :active)
    Fabricate(:severed_relationship)

    batches = []
    event.each_affected_account_id_batch { |ids| batches << ids }

    expect(batches).to eq([local_account.id, second_account.id].sort.map { |id| [id] })
  end
end
