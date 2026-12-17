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
      status.text = 'No tags'
      Posting::Revision.commit!(status)
      status.reload
      events = capture_notifications('sql.active_record') { subject.call(status) }

      reads = capture_notifications('sql.qsql') { expect(status.tags).to be_empty }
      expect(reads).to be_empty
      expect(events.none? { |event| event.payload[:name] != 'SCHEMA' && event.payload[:sql]&.include?('statuses_tags') }).to be(true)
    end

    it 'does not open a write transaction when no tag links change' do
      status = Fabricate(:status, visibility: :public, text: 'No tags').reload
      expect(Status).not_to receive(:write)

      subject.call(status)
    end

    it 'uses normal tag reconciliation if existing tags are attached' do
      status.text = 'No tags now'
      Posting::Revision.commit!(status)
      status.add_tag(Fabricate(:tag, name: 'one'))

      subject.call(status.reload)

      expect(status.reload.tags).to be_empty
    end

    it 'moves featured usage only for changed tags and keeps unchanged links', :aggregate_failures do
      status.text = '#common #old'
      Posting::Revision.commit!(status)
      subject.call(status)
      common = FeaturedTags.create!(status.account, 'common')
      old = FeaturedTags.create!(status.account, 'old')
      added = FeaturedTags.create!(status.account, 'new')
      status.text = '#common #new'
      Posting::Revision.commit!(status)
      labels = capture_notifications('sql.qsql') { subject.call(status) }.map { |event| event.payload[:label] }

      expect(labels.count('StatusGraphQueries::AddStatusTag')).to eq(1)
      expect(labels.count('StatusGraphQueries::RemoveStatusTag')).to eq(1)
      expect(FeaturedTags.find_by_name(status.account, common.tag.name).statuses_count).to eq(1)
      expect(FeaturedTags.find_by_name(status.account, old.tag.name).statuses_count).to eq(0)
      expect(FeaturedTags.find_by_name(status.account, added.tag.name).statuses_count).to eq(1)
    end

    it 'applies the tags from the status text' do
      expect { subject.call(status) }
        .to change(Tag, :count).by(2)
      expect(status.reload.tags.map(&:name))
        .to contain_exactly('one', 'two')
    end
  end
end
