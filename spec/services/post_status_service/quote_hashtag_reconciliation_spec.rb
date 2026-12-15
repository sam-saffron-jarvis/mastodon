# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Hashtag reconciliation for a new quote', :clean_committed_records, use_transactional_tests: false do
  let!(:status) { Fabricate(:status, text: 'A post with a quote', visibility: :public) }
  let(:query) { StatusGraphQueries::TagsForStatus }

  it 'samples the tag set once and reuses the empty snapshot without a redundant write', :aggregate_failures do
    expect(query).to receive(:call).once.with(anything, status_id: status.id).and_call_original
    expect(StatusGraphQueries::AddStatusTag).not_to receive(:call)
    expect(StatusGraphQueries::RemoveStatusTag).not_to receive(:call)

    ProcessHashtagsService.new.call(status)

    expect(status.tags).to be_empty
  end

  it 'honors the same status snapshot if another connection attaches a tag after the read', :aggregate_failures do
    tag = Fabricate(:tag, name: 'afterquotesample')
    expect(status.tags).to be_empty
    Qsql.direct_source.with(connection_owner: ApplicationRecord, allowed_writes: ['StatusGraphQueries::AddStatusTag']) do |db|
      StatusGraphQueries::AddStatusTag.call(db, status_id: status.id, tag_id: tag.id)
    end

    events = capture_notifications('sql.qsql') { ProcessHashtagsService.new.call(status) }

    expect(events.pluck(:payload).pluck(:label)).not_to include('StatusGraphQueries::TagsForStatus')
    expect(status.tags).to be_empty
    expect(status.reload.tags).to eq([tag])
  end

  it 'reconciles a tag attached before the first read rather than assuming the post has no tags', :aggregate_failures do
    tag = Fabricate(:tag, name: 'latequote')
    Status.find(status.id).add_tag(tag)
    expect(query).to receive(:call).twice.with(anything, status_id: status.id).and_call_original

    ProcessHashtagsService.new.call(status)

    expect(status.reload.tags).to be_empty
  end
end
