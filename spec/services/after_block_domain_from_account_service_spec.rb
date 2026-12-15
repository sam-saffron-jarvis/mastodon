# frozen_string_literal: true

require 'rails_helper'

RSpec.describe AfterBlockDomainFromAccountService do
  subject { described_class.new }

  let(:wolf) { Fabricate(:account, username: 'wolf', domain: 'evil.org', inbox_url: 'https://evil.org/wolf/inbox', protocol: :activitypub) }
  let(:dog)  { Fabricate(:account, username: 'dog', domain: 'evil.org', inbox_url: 'https://evil.org/dog/inbox', protocol: :activitypub) }
  let(:alice) { Fabricate(:account, username: 'alice') }

  before do
    NotificationPermission.create!(account: alice, from_account: wolf)

    wolf.follow!(alice)
    alice.follow!(dog)
  end

  it 'purge followers from blocked domain, remove notification permissions, sends `Reject->Follow`, and records severed relationships', :aggregate_failures do
    expect { subject.call(alice, 'evil.org') }
      .to change { wolf.following?(alice) }.from(true).to(false)
      .and change { NotificationPermission.exists?(account: alice, from_account: wolf) }.from(true).to(false)

    expect(ActivityPub::DeliveryWorker.jobs.pluck('args')).to contain_exactly(
      [a_string_including('"type":"Reject"'), alice.id, wolf.inbox_url],
      [a_string_including('"type":"Undo"'), alice.id, dog.inbox_url]
    )

    severed_relationships = alice.severed_relationships.to_a
    expect(severed_relationships.count).to eq 2
    expect(severed_relationships[0].relationship_severance_event).to eq severed_relationships[1].relationship_severance_event
    expect(severed_relationships.map { |rel| [rel.account, rel.target_account] }).to contain_exactly([wolf, alice], [alice, dog])
  end

  it 'keeps subdomain and other recipient relationships and notifications across cleanup batches' do
    stub_const('AfterBlockDomainFromAccountService::BATCH_SIZE', 1)
    subdomain = Fabricate(:account, domain: 'sub.evil.org')
    another_recipient = Fabricate(:account)
    removed_follow = wolf.follow!(alice)
    subdomain_follow = subdomain.follow!(alice)
    other_follow = wolf.follow!(another_recipient)
    removed_notification = Fabricate(:notification, account: alice, activity: removed_follow)
    subdomain_notification = Fabricate(:notification, account: alice, activity: subdomain_follow)
    other_notification = Fabricate(:notification, account: another_recipient, activity: other_follow)
    NotificationPermission.create!(account: another_recipient, from_account: wolf)

    subject.call(alice, 'evil.org')

    expect(Notification.find_by(id: removed_notification.id)).to be_nil
    expect(Notification.find(subdomain_notification.id)).to eq(subdomain_notification)
    expect(Notification.find(other_notification.id)).to eq(other_notification)
    expect(subdomain.following?(alice)).to be(true)
    expect(wolf.following?(another_recipient)).to be(true)
    expect(NotificationPermission.exists?(account: another_recipient, from_account: wolf)).to be(true)
  end
end
