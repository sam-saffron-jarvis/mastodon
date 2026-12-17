# frozen_string_literal: true

require 'rails_helper'

RSpec.describe PublishScheduledAnnouncementWorker do
  subject { described_class.new }

  let!(:remote_account) { Fabricate(:account, domain: 'domain.com', username: 'foo', uri: 'https://domain.com/users/foo') }
  let!(:remote_status) { Fabricate(:status, uri: 'https://domain.com/users/foo/12345', account: remote_account) }
  let!(:local_status) { Fabricate(:status) }
  let(:scheduled_announcement) { Fabricate(:announcement, text: "rebooting very soon, see #{ActivityPub::TagManager.instance.uri_for(remote_status)} and #{ActivityPub::TagManager.instance.uri_for(local_status)}") }

  describe 'perform' do
    before do
      service = instance_double(FetchRemoteStatusService)
      allow(FetchRemoteStatusService).to receive(:new).and_return(service)
      allow(service).to receive(:call).with('https://domain.com/users/foo/12345') { remote_status.reload }
    end

    it 'updates the linked statuses' do
      expect { subject.perform(scheduled_announcement.id) }
        .to change { scheduled_announcement.reload.status_ids }.from(nil).to([remote_status.id, local_status.id])
    end
  end

  it 'does not retry a queued publication whose announcement has been deleted' do
    scheduled_announcement.destroy!
    expect(Status).not_to receive(:from_text)
    expect { subject.perform(scheduled_announcement.id) }.not_to raise_error
  end

  it 'does not republish an announcement withdrawn before the job started' do
    scheduled_announcement.unpublish!
    expect(Status).not_to receive(:from_text)
    subject.perform(scheduled_announcement.id)
    expect(scheduled_announcement.reload).not_to be_published
  end

  it 'does not broadcast stale text if an administrator edits during link resolution' do
    announcement = Fabricate(:announcement, text: 'Before')
    allow(Status).to receive(:from_text).with('Before') do
      announcement.edit(text: 'After')
      [local_status]
    end
    expect(InlineRenderer).not_to receive(:render)
    subject.perform(announcement.id)
    expect(announcement.reload).to have_attributes(text: 'After', status_ids: nil)
  end
end
