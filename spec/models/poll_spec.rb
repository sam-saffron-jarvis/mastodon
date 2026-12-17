# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Poll do
  it_behaves_like 'Expireable'

  describe 'versioned poll changes' do
    it 'does not delete a newer poll or its ballots through a stale snapshot', :aggregate_failures do
      poll = Fabricate(:poll)
      vote = Fabricate(:poll_vote, poll:)
      stale = described_class.find(poll.id)
      poll.reload
      poll.hide_totals = true
      poll.save!

      expect { stale.destroy }.to raise_error(Mastodon::Persistence::StaleObjectError)
      expect(stale).not_to be_destroyed
      expect(poll.reload).to be_hide_totals
      expect(poll.own_votes(vote.account)).to contain_exactly(vote.choice)
    end

    it 'prevents an edit from moving a poll to another status' do
      poll = Fabricate(:poll)
      original = poll.status_id
      poll.status_id = Fabricate(:status).id

      expect { poll.save! }.to raise_error(ArgumentError)
      expect(poll.reload.status_id).to eq(original)
    end

    it 'preserves newer vote totals when the version check rejects an edit' do
      poll = Fabricate(:poll, voters_count: 0)
      stale = described_class.find(poll.id)
      poll.cached_tallies = [3, 4]
      poll.voters_count = 7
      poll.save!
      stale.options = %w(Yesterday Today)

      expect { stale.save! }.to raise_error(Mastodon::Persistence::StaleObjectError)
      expect(stale.reload).to have_attributes(options: %w(Foo Bar), votes_count: 7, voters_count: 7)
    end
  end

  describe '#dup' do
    it 'copies typed attributes without sharing mutable values or validation errors' do
      poll = Fabricate(:poll, options: %w(One Two))
      poll.errors.add(:options, :invalid)

      copy = poll.dup
      copy.options << 'Three'

      expect(copy).to be_new_record
      expect(copy.id).to be_nil
      expect(copy.errors).to be_empty
      expect(poll.options).to eq(%w(One Two))
      expect(poll.errors[:options]).not_to be_empty
    end
  end

  describe '#reset_votes!' do
    let(:poll) { Fabricate :poll, cached_tallies: [2, 3], votes_count: 5, voters_count: 5 }
    let!(:vote) { Fabricate :poll_vote, poll: }

    it 'does not erase ballots if a concurrent change wins the lock' do
      stale = described_class.find(poll.id)
      poll.reload
      poll.hide_totals = true
      poll.save!

      expect { stale.reset_votes! }.to raise_error(Mastodon::Persistence::StaleObjectError)
      expect(poll.own_votes(vote.account)).to contain_exactly(vote.choice)
    end

    it 'resets ballots inside the caller transaction without opening a nested write' do
      expect(described_class).to receive(:write).once.and_call_original

      described_class.write { |db, transaction| poll.reset_votes!(db:, transaction:) }

      expect(poll.reload).to have_attributes(cached_tallies: [0, 0], votes_count: 0, voters_count: 0)
    end

    it 'resets vote data and deletes votes' do
      expect { poll.reset_votes! }
        .to change(poll, :cached_tallies).to([0, 0])
        .and change(poll, :votes_count).to(0)
        .and(change(poll, :voters_count).to(0))
      expect(poll.own_votes(vote.account)).to be_empty
      expect(poll.reload).to have_attributes(cached_tallies: [0, 0], votes_count: 0, voters_count: 0)
    end
  end

  describe 'Validations' do
    subject { Fabricate.build(:poll) }

    it { is_expected.to validate_presence_of(:expires_at) }
    it { is_expected.to_not allow_value([]).for(:options) }
  end

  describe 'Callbacks' do
    describe 'Normalizing options' do
      context 'when values are missing and padded' do
        let(:poll) { Fabricate.build :poll }

        before { poll.options = ['One', '', '  Three  '] }

        it 'strips and compacts the array' do
          expect { poll.valid? }
            .to change(poll, :options).to(%w(One Three))
        end
      end
    end
  end

  describe '#loaded_options' do
    before { poll.options = %w(One Two) }

    context 'with a poll hiding totals' do
      let(:poll) { Fabricate.build :poll, hide_totals: true }

      it 'returns serialized option values' do
        expect(poll.loaded_options)
          .to be_an(Array)
          .and contain_exactly(
            be_a(Poll::Option).and(have_attributes(poll:, id: '0', votes_count: nil, title: /One/)),
            be_a(Poll::Option).and(have_attributes(poll:, id: '1', votes_count: nil, title: /Two/))
          )
      end
    end

    context 'with an expired poll' do
      let(:poll) { Fabricate.build :poll, expires_at: 5.days.ago }

      it 'returns serialized option values' do
        expect(poll.loaded_options)
          .to be_an(Array)
          .and contain_exactly(
            be_a(Poll::Option).and(have_attributes(poll:, id: '0', votes_count: 0, title: /One/)),
            be_a(Poll::Option).and(have_attributes(poll:, id: '1', votes_count: 0, title: /Two/))
          )
      end
    end
  end
end
