-- Found while preparing the live deployment plan (the user asked how a new
-- building gets its delivery companies, service categories, and gate once
-- the sample "Sunrise Residency" building is eventually deleted from live).
-- Answer: it didn't. Those three things were only ever created for the one
-- hardcoded sample building_id, directly in migrations 0007/0013 -- there is
-- no admin UI anywhere in this app that lets anyone add a gate, delivery
-- company, or service category, and create-building.html only ever inserts
-- into buildings. Every building created through the real app today starts
-- with zero gates (guard-entry.html has nothing to assign a visit to), zero
-- delivery companies (the delivery dropdown is empty), and zero service
-- categories (service requests can't be categorized at all) -- unusable out
-- of the box for a real customer.
--
-- Fix: an AFTER INSERT trigger on buildings that seeds the same sensible
-- defaults the sample building got -- one "Main Gate" plus the same
-- delivery-company and service-category lists -- for every new building,
-- not just one hardcoded one. An admin can still rename/deactivate/add to
-- these afterward through whatever admin UI exists for those tables (today:
-- none, so this is also the only way those rows ever come to exist at all --
-- a real admin UI for managing them is a separate, larger gap not fixed
-- here, since it's a missing feature rather than a security bug).
create function public.seed_default_building_refs()
returns trigger
language plpgsql
security definer set search_path = public
as $$
begin
    insert into public.gates (building_id, name) values (new.id, 'Main Gate');

    insert into public.delivery_companies (building_id, name, icon, sort_order) values
        (new.id, 'Zomato', 'fa-utensils', 1),
        (new.id, 'Swiggy', 'fa-motorcycle', 2),
        (new.id, 'Zepto', 'fa-bolt', 3),
        (new.id, 'Blinkit', 'fa-basket-shopping', 4),
        (new.id, 'Amazon', 'fa-box', 5),
        (new.id, 'Flipkart', 'fa-box-open', 6),
        (new.id, 'Other', 'fa-truck', 7);

    insert into public.service_categories (building_id, name, icon, sort_order) values
        (new.id, 'Plumber', 'fa-faucet', 1),
        (new.id, 'Electrician', 'fa-bolt', 2),
        (new.id, 'Borewell', 'fa-water', 3),
        (new.id, 'Lift', 'fa-elevator', 4),
        (new.id, 'Water Tank', 'fa-tank-water', 5),
        (new.id, 'Generator', 'fa-plug-circle-bolt', 6),
        (new.id, 'Cleaning', 'fa-broom', 7),
        (new.id, 'Pest Control', 'fa-bug-slash', 8),
        (new.id, 'CCTV', 'fa-video', 9),
        (new.id, 'Carpentry', 'fa-hammer', 10),
        (new.id, 'Painting', 'fa-paint-roller', 11),
        (new.id, 'Civil Repair', 'fa-trowel', 12),
        (new.id, 'Other', 'fa-ellipsis', 13);

    return new;
end;
$$;

create trigger trg_seed_default_building_refs
    after insert on public.buildings
    for each row execute function public.seed_default_building_refs();
