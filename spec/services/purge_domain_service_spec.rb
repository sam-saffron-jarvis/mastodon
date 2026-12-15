# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PurgeDomainService do
  subject { described_class.new }

  let(:domain) { 'obsolete.org' }
  let!(:account) { Fabricate(:account, domain: domain) }
  let!(:status_plain) { Fabricate(:status, account: account) }
  let!(:status_with_attachment) { Fabricate(:status, account: account) }
  let!(:attachment) { Fabricate(:media_attachment, account: account, status: status_with_attachment, file: attachment_fixture('attachment.jpg')) }

  describe 'for a suspension' do
    it 'refreshes instance view and removes associated records' do
      expect { subject.call(domain) }
        .to change { domain_instance_exists }.from(true).to(false)

      expect { account.reload }.to raise_exception ActiveRecord::RecordNotFound
      expect { status_plain.reload }.to raise_exception ActiveRecord::RecordNotFound
      expect { status_with_attachment.reload }.to raise_exception ActiveRecord::RecordNotFound
      expect { attachment.reload }.to raise_exception ActiveRecord::RecordNotFound
    end

    def domain_instance_exists
      Instance.exists?(domain: domain)
    end
  end

  it 'marks only matching domain block severance events as purged without changing their timestamps' do
    server_block = Fabricate(:relationship_severance_event, target_name: domain, type: :domain_block)
    user_block = Fabricate(:relationship_severance_event, target_name: domain, type: :user_domain_block)
    suspension = Fabricate(:relationship_severance_event, target_name: domain, type: :account_suspension)
    unrelated = Fabricate(:relationship_severance_event, target_name: 'elsewhere.example', type: :domain_block)

    subject.call(domain)

    expect(RelationshipSeveranceEvent.lookup(server_block.id)).to have_attributes(purged: true, updated_at: server_block.updated_at)
    expect(RelationshipSeveranceEvent.lookup(user_block.id)).to have_attributes(purged: true, updated_at: user_block.updated_at)
    expect(RelationshipSeveranceEvent.lookup(suspension.id)).not_to be_purged
    expect(RelationshipSeveranceEvent.lookup(unrelated.id)).not_to be_purged
  end
end
