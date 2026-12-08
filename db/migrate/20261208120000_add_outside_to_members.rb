class AddOutsideToMembers < ActiveRecord::Migration[8.1]
  def change
    add_column :members, :outside, :boolean, default: false, null: false
  end
end
