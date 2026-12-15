# frozen_string_literal: true

require 'rails_helper'

RSpec.describe RemovalWorker do
  let(:worker) { described_class.new }
  let(:account) { Fabricate(:account) }
  let(:status) { Fabricate(:status, account:) }

  it 'removes an already discarded status and its discarded boost once', :aggregate_failures do
    media = Fabricate(:media_attachment, account:, status:)
    booster = Fabricate(:account)
    boost = ReblogService.new.call(booster, status)
    status.discard_with_reblogs

    2.times { worker.perform(status.id, { 'redraft' => true }) }

    expect(Status.with_discarded.find_by(id: status.id)).to be_nil
    expect(Status.with_discarded.find_by(id: boost.id)).to be_nil
    expect(MediaAttachment.find(media.id)).to have_attributes(account_id: account.id, status_id: nil)
    expect(account.reload.statuses_count).to eq(0)
    expect(booster.reload.statuses_count).to eq(0)
  end

  it 'deletes attachments when the caller requested permanent media removal' do
    media = Fabricate(:media_attachment, account:, status:)
    status.discard_with_reblogs

    worker.perform(status.id, { 'redraft' => false })

    expect { MediaAttachment.find(media.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
  end

  it 'returns true for a non-existent record' do
    expect(worker.perform(123_123_123)).to be(true)
  end
end
