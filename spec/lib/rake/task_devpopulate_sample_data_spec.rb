# frozen_string_literal: true

require 'rails_helper'
require 'rake'

RSpec.describe Rake::Task do
  describe 'dev:populate_sample_data' do
    subject { described_class['dev:populate_sample_data'] }

    before do
      Rails.application.load_tasks unless described_class.tasks.any?
      subject.reenable
    end

    describe '.invoke' do
      context 'when the task is invoked successfully' do
        it 'runs without aborting' do
          expect { subject.invoke }.to_not raise_error
        end

        it 'creates working examples and can be run again without creating duplicates' do
          expect { subject.invoke }
            .to change(Account, :count).by(3)
            .and change(User, :count).by(2)
            .and change(Status, :count).by(31)
            .and change(Quote, :count).by(14)

          account = Account.find_local!('showcase_account')
          expect(account.user).to be_approved.and be_confirmed
          expect(Status.find(10_000_000).poll.options).to eq(['ceci est un choix', 'ceci est un autre choix'])
          expect(MediaAttachment.find(10_000_000).status_id).to eq(10_000_004)
          expect(Quote.find_by(status_id: 10_000_016).quoted_status_id).to eq(10_000_016)
          expect(Report.filed_by_account(Account.find_local!('showcase_sidekick').id).map(&:comment))
            .to contain_exactly('not very nice', 'very unique comment')

          subject.reenable
          expect { subject.invoke }
            .to not_change(Account, :count)
            .and not_change(User, :count)
            .and not_change(Status, :count)
            .and not_change(Quote, :count)
            .and not_change(Report, :count)
            .and not_change(MediaAttachment, :count)
        end
      end
    end
  end
end
