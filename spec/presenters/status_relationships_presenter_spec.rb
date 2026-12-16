# frozen_string_literal: true

require 'rails_helper'

RSpec.describe StatusRelationshipsPresenter do
  describe 'filters' do
    let(:presenter) { described_class.new(statuses, current_account_id) }
    let(:current_account_id) { Fabricate(:account).id }

    context 'when post includes filtered terms' do
      let(:statuses) { [Fabricate(:status, text: 'this toot is about that banned word'), Fabricate(:status, reblog: Fabricate(:status, text: 'this toot is about an irrelevant word'))] }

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

      unrelated = Fabricate(:status)
      Fabricate(:favourite, account: viewer, status: unrelated)
      Fabricate(:bookmark, account: viewer, status: unrelated)
      Fabricate(:favourite, status: own_status)
      Fabricate(:bookmark, status: own_status)
      Fabricate(:status, reblog: own_status)
      create_conversation_mute(Fabricate(:account), own_status.conversation)
      options = expected.transform_values { |map| map.transform_values { false } }

      [false, true].each do |batch_flags|
        reads = capture_notifications('sql.qsql') do
          expect(described_class.new(statuses, viewer.id, batch_flags:)).to have_attributes(expected)
        end
        expect(reads.map { |event| event.payload[:label] }.grep(/StatusFlags|StatusIds|MutesMap|ReblogOfByAccount/)).to eq(['NativeTimelineRelationshipQueries::StatusFlags'])
        expect(described_class.new(statuses, viewer.id, batch_flags:, **options)).to have_attributes(options)
      end
    end

    it 'does not issue a flag query for empty inputs or read relationships for an anonymous page' do
      allow(FilterCache).to receive(:for_account).and_call_original
      expect(FilterCache).not_to receive(:for_account).with(nil, anything)
      expect(NativeTimelineRelationshipQueries::StatusFlags).not_to receive(:call)

      [false, true].each do |batch_flags|
        expect(described_class.new([], viewer.id, batch_flags:).mutes_map).to be_empty
        anonymous = described_class.new(statuses, nil, batch_flags:, mutes_map: { other_status.conversation_id => true })
        expect(anonymous).to have_attributes(reblogs_map: {}, favourites_map: {}, bookmarks_map: {}, mutes_map: {}, pins_map: {}, filters_map: {}, attributes_map: {})
      end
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
