# frozen_string_literal: true

class CreateSpamHolds < ActiveRecord::Migration[8.1]
  def change
    create_table :spam_holds do |t|
      t.references :account, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :from_account, null: false, foreign_key: { to_table: :accounts, on_delete: :cascade }
      t.references :last_status, foreign_key: { to_table: :statuses, on_delete: :nullify }
      t.integer :reason, null: false
      t.datetime :released_at
      t.datetime :noticed_at

      t.timestamps
    end

    add_index :spam_holds, [:account_id, :from_account_id], unique: true
  end
end
