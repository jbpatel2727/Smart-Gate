insert into public.gates (building_id, name) values
    ('00000000-0000-0000-0000-000000000001', 'Main Gate');

insert into public.delivery_companies (building_id, name, icon, sort_order) values
    ('00000000-0000-0000-0000-000000000001', 'Zomato', 'fa-utensils', 1),
    ('00000000-0000-0000-0000-000000000001', 'Swiggy', 'fa-motorcycle', 2),
    ('00000000-0000-0000-0000-000000000001', 'Zepto', 'fa-bolt', 3),
    ('00000000-0000-0000-0000-000000000001', 'Blinkit', 'fa-basket-shopping', 4),
    ('00000000-0000-0000-0000-000000000001', 'Amazon', 'fa-box', 5),
    ('00000000-0000-0000-0000-000000000001', 'Flipkart', 'fa-box-open', 6),
    ('00000000-0000-0000-0000-000000000001', 'Other', 'fa-truck', 7);
