# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProcessHashtagsService do
  describe '#call' do
    let(:status) { Fabricate(:status, visibility: :public, text: 'With tags #one #two') }

    it 'leaves the stock tag writer in charge when the text includes hashtags' do
      allow(NativeStatusCreationQueries::HasAttachedTags).to receive(:call).and_call_original

      subject.call(status, empty_tags_source: Qsql.source)

      expect(status.reload.tags.map(&:name)).to contain_exactly('one', 'two')
      expect(NativeStatusCreationQueries::HasAttachedTags).not_to have_received(:call)
    end

    it 'preloads empty tags without querying the association through Active Record' do
      status.update!(text: 'No tags')
      status.reload
      events = capture_notifications('sql.active_record') { subject.call(status, empty_tags_source: Qsql.source) }

      expect(status.association(:tags)).to be_loaded
      expect(status.tags).to be_empty
      expect(events.none? { |event| event.payload[:name] != 'SCHEMA' && event.payload[:sql]&.include?('statuses_tags') }).to be(true)
    end

    it 'uses normal tag reconciliation if existing tags are attached' do
      status.update!(text: 'No tags now')
      status.tags << Fabricate(:tag, name: 'one')

      subject.call(status.reload, empty_tags_source: Qsql.source)

      expect(status.reload.tags).to be_empty
    end

    it 'applies the tags from the status text' do
      expect { subject.call(status) }
        .to change(Tag, :count).by(2)
      expect(status.reload.tags.map(&:name))
        .to contain_exactly('one', 'two')
    end
  end
end
