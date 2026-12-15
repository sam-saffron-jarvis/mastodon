# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusRelationshipsPresenter do
  describe '.initialize' do
    before do
      allow(Status).to receive(:reblogs_map).with(match_array(status_ids), current_account_id).and_return(default_map)
      allow(Status).to receive(:favourites_map).with(status_ids, current_account_id).and_return(default_map)
      allow(Status).to receive(:bookmarks_map).with(status_ids, current_account_id).and_return(default_map)
      allow(Status).to receive(:mutes_map).with(anything, current_account_id).and_return(default_map)
      allow(Status).to receive(:pins_map).with(anything, current_account_id).and_return(default_map)
    end

    let(:presenter)          { described_class.new(statuses, current_account_id, **options) }
    let(:current_account_id) { Fabricate(:account).id }
    let(:statuses)           { [Fabricate(:status)] }
    let(:status_ids)         { statuses.map(&:id) + statuses.filter_map(&:reblog_of_id) }
    let(:default_map)        { { 1 => true } }

    context 'when options are not set' do
      let(:options) { {} }

      it 'sets default maps' do
        expect(presenter).to have_attributes(
          reblogs_map: eq(default_map),
          favourites_map: eq(default_map),
          bookmarks_map: eq(default_map),
          mutes_map: eq(default_map),
          pins_map: eq(default_map)
        )
      end
    end

    context 'when options[:reblogs_map] is set' do
      let(:options) { { reblogs_map: { 2 => true } } }

      it 'sets @reblogs_map merged with default_map and options[:reblogs_map]' do
        expect(presenter.reblogs_map).to eq default_map.merge(options[:reblogs_map])
      end
    end

    context 'when options[:favourites_map] is set' do
      let(:options) { { favourites_map: { 3 => true } } }

      it 'sets @favourites_map merged with default_map and options[:favourites_map]' do
        expect(presenter.favourites_map).to eq default_map.merge(options[:favourites_map])
      end
    end

    context 'when options[:bookmarks_map] is set' do
      let(:options) { { bookmarks_map: { 4 => true } } }

      it 'sets @bookmarks_map merged with default_map and options[:bookmarks_map]' do
        expect(presenter.bookmarks_map).to eq default_map.merge(options[:bookmarks_map])
      end
    end

    context 'when options[:mutes_map] is set' do
      let(:options) { { mutes_map: { 5 => true } } }

      it 'sets @mutes_map merged with default_map and options[:mutes_map]' do
        expect(presenter.mutes_map).to eq default_map.merge(options[:mutes_map])
      end
    end

    context 'when options[:pins_map] is set' do
      let(:options) { { pins_map: { 6 => true } } }

      it 'sets @pins_map merged with default_map and options[:pins_map]' do
        expect(presenter.pins_map).to eq default_map.merge(options[:pins_map])
      end
    end

    context 'when post includes filtered terms' do
      let(:statuses) { [Fabricate(:status, text: 'this toot is about that banned word'), Fabricate(:status, reblog: Fabricate(:status, text: 'this toot is about an irrelevant word'))] }
      let(:options) { {} }

      before do
        FilterRepository.new(Account.find(current_account_id)).create!(Filters::Category.new(phrase: 'filter1', context: %w(home), action: :hide, keywords_attributes: [{ keyword: 'banned' }, { keyword: 'irrelevant' }]))
      end

      it 'sets @filters_map to filter top-level status' do
        matched_filters = presenter.filters_map[statuses[0].id]

        expect(matched_filters)
          .to be_an(Array)
          .and have_attributes(size: 1)
          .and contain_exactly(
            have_attributes(
              filter: have_attributes(title: 'filter1'),
              keyword_matches: contain_exactly('banned')
            )
          )
      end

      it 'sets @filters_map to filter reblogged status' do
        matched_filters = presenter.filters_map[statuses[1].reblog_of_id]

        expect(matched_filters)
          .to be_an(Array)
          .and have_attributes(size: 1)
          .and contain_exactly(
            have_attributes(
              filter: have_attributes(title: 'filter1'),
              keyword_matches: contain_exactly('irrelevant')
            )
          )
      end
    end

    context 'when post includes filtered individual statuses' do
      let(:statuses) { [Fabricate(:status, text: 'hello world'), Fabricate(:status, reblog: Fabricate(:status, text: 'this toot is about an irrelevant word'))] }
      let(:options) { {} }

      before do
        filter = FilterRepository.new(Account.find(current_account_id)).create!(Filters::Category.new(phrase: 'filter1', context: %w(home), action: :hide))
        FilterRepository.new(Account.find(current_account_id)).create_status_rule!(filter.id, status_id: statuses[0].id)
        FilterRepository.new(Account.find(current_account_id)).create_status_rule!(filter.id, status_id: statuses[1].reblog_of_id)
      end

      it 'sets @filters_map to filter top-level status' do
        matched_filters = presenter.filters_map[statuses[0].id]

        expect(matched_filters)
          .to be_an(Array)
          .and have_attributes(size: 1)
          .and contain_exactly(
            have_attributes(
              filter: have_attributes(title: 'filter1'),
              status_matches: contain_exactly(statuses.first.id)
            )
          )
      end

      it 'sets @filters_map to filter reblogged status' do
        matched_filters = presenter.filters_map[statuses[1].reblog_of_id]

        expect(matched_filters)
          .to be_an(Array)
          .and have_attributes(size: 1)
          .and contain_exactly(
            have_attributes(
              filter: have_attributes(title: 'filter1'),
              status_matches: contain_exactly(statuses.second.reblog_of_id)
            )
          )
      end
    end
  end

  describe 'batched timeline flags' do
    let(:viewer) { Fabricate(:account) }
    let(:own_status) { Fabricate(:status, account: viewer) }
    let(:other_status) { Fabricate(:status) }
    let(:statuses) { [own_status, other_status] }

    it 'keeps the same reblog, favourite, bookmark, mute, and pin maps', :aggregate_failures do
      boost = Fabricate(:status, account: viewer, reblog: other_status)
      boost.discard!
      expect(viewer.reblogged?(other_status)).to be(false)
      expect(Status.reblogs_map([other_status.id], viewer.id)).to eq(other_status.id => true)
      expect(Status.reblogs_map([other_status.id], other_status.account_id)).to be_empty
      Fabricate(:favourite, account: viewer, status: other_status)
      Fabricate(:bookmark, account: viewer, status: other_status)
      viewer.mute_conversation!(other_status.conversation)
      Fabricate(:status_pin, account: viewer, status: own_status)
      expected = {
        reblogs_map: { other_status.id => true },
        favourites_map: { other_status.id => true },
        bookmarks_map: { other_status.id => true },
        mutes_map: { other_status.conversation_id => true },
        pins_map: { own_status.id => true },
      }

      expect(described_class.new(statuses, viewer.id)).to have_attributes(expected)
      expect(described_class.new(statuses, viewer.id, batch_flags: true)).to have_attributes(expected)
    end

    it 'loads quote author blocks and follows once without broadening the author set', :aggregate_failures do
      author = other_status.account
      outsider = Fabricate(:account)
      Fabricate(:follow, account: viewer, target_account: author)
      Fabricate(:follow, account: viewer, target_account: outsider)
      Fabricate(:block, account: author, target_account: viewer)
      presenter = described_class.new(statuses, viewer.id, batch_flags: true)

      events = capture_notifications('sql.qsql') { 2.times { presenter.preload_quote_author_relations!(viewer) } }

      expect(events.map { |event| event.payload[:label] }).to eq(['NativeTimelineRelationshipQueries::QuoteAuthorFlags'])
      expect(viewer.following?(author)).to be true
      expect(viewer.blocked_by?(author)).to be true
      expect(viewer.following?(outsider)).to be false
    end
  end
end
