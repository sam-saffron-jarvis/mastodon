# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account::Silences do
  describe 'Scopes' do
    describe 'the silenced account filter' do
      let!(:silenced_account) { Fabricate :account, silenced: true }

      before { Fabricate :account, silenced: false }

      it 'returns an array of accounts who are silenced' do
        expect(AccountFilter.new(status: 'silenced').page(1))
          .to contain_exactly(silenced_account)
      end
    end
  end
end
