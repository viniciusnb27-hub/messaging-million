import { ChevronLeft, ChevronRight, Star } from "lucide-react";
import { useEffect, useState } from "react";
import { Skeleton } from "../ui";
import type { VehiclePhoto } from "./inventory-data";
import { VehiclePhotoFallback } from "./VehicleCard";

export function VehicleGallery({
  photos,
  loading,
  label,
}: {
  photos: readonly VehiclePhoto[];
  loading: boolean;
  label: string;
}) {
  const [index, setIndex] = useState(0);

  useEffect(() => {
    if (index >= photos.length) setIndex(0);
  }, [index, photos.length]);

  if (loading) return <Skeleton className="vehicle-gallery-skeleton" />;
  if (!photos.length) {
    return (
      <div className="vehicle-gallery">
        <div className="vehicle-gallery-main">
          <VehiclePhotoFallback label={label} />
        </div>
      </div>
    );
  }

  const current = photos[Math.min(index, photos.length - 1)];
  const move = (step: number) =>
    setIndex((value) => (value + step + photos.length) % photos.length);

  return (
    <div
      className="vehicle-gallery"
      aria-roledescription="galeria"
      aria-label={`Fotos de ${label}`}
    >
      <div className="vehicle-gallery-main">
        {current?.url ? (
          <img src={current.url} alt={current.caption ?? `${label}, foto ${index + 1}`} />
        ) : (
          <VehiclePhotoFallback label={label} />
        )}
        {photos.length > 1 && (
          <>
            <button
              type="button"
              className="vehicle-gallery-nav is-prev"
              aria-label="Foto anterior"
              onClick={() => move(-1)}
            >
              <ChevronLeft size={20} aria-hidden="true" />
            </button>
            <button
              type="button"
              className="vehicle-gallery-nav is-next"
              aria-label="Próxima foto"
              onClick={() => move(1)}
            >
              <ChevronRight size={20} aria-hidden="true" />
            </button>
          </>
        )}
        <span className="vehicle-gallery-counter" aria-live="polite">
          {index + 1} de {photos.length}
        </span>
      </div>
      {photos.length > 1 && (
        <ul className="vehicle-gallery-thumbs">
          {photos.map((photo, photoIndex) => (
            <li key={photo.id}>
              <button
                type="button"
                className={photoIndex === index ? "is-active" : undefined}
                aria-label={`Ver foto ${photoIndex + 1}${photo.isCover ? " (capa)" : ""}`}
                aria-pressed={photoIndex === index}
                onClick={() => setIndex(photoIndex)}
              >
                {photo.url ? <img src={photo.url} alt="" /> : <span>{photoIndex + 1}</span>}
                {photo.isCover && (
                  <Star size={12} className="vehicle-gallery-cover" aria-hidden="true" />
                )}
              </button>
            </li>
          ))}
        </ul>
      )}
    </div>
  );
}
