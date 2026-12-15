# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProcessHashtagsService do
  describe '#call' do
    let(:status) { Fabricate(:status, visibility: :public, text: 'With tags #one #two') }

    it 'leaves the stock tag writer in charge when the text includes hashtags' do
      subject.call(status)

      expect(status.reload.tags.map(&:name)).to contain_exactly('one', 'two')
    end

    it 'preloads empty tags without querying the association through Active Record' do
      status.update!(text: 'No tags')
      status.reload
      events = capture_notifications('sql.active_record') { subject.call(status) }

      reads = capture_notifications('sql.qsql') { expect(status.tags).to be_empty }
      expect(reads).to be_empty
      expect(events.none? { |event| event.payload[:name] != 'SCHEMA' && event.payload[:sql]&.include?('statuses_tags') }).to be(true)
    end

    it 'uses normal tag reconciliation if existing tags are attached' do
      status.update!(text: 'No tags now')
      status.add_tag(Fabricate(:tag, name: 'one'))

      subject.call(status.reload)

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
